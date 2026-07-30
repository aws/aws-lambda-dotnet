using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Globalization;

namespace Microsoft.Extensions.Logging
{
    internal class LambdaILogger : ILogger
    {
        private const string ORIGINAL_FORMAT_KEY = "{OriginalFormat}";
        private const int MESSAGE_TEMPLATE_PARSE_CACHE_MAXSIZE = 1024;

        private static readonly ConcurrentDictionary<string, IReadOnlyList<string>> MESSAGE_TEMPLATE_PARSE_CACHE =
            new ConcurrentDictionary<string, IReadOnlyList<string>>();
        private static readonly char[] PROPERTY_NAME_DELIMITERS = { ',', ':' };

        /// <summary>
        /// The set of JSON property names written unconditionally by the Lambda RuntimeSupport JSON log formatter
        /// (Amazon.Lambda.RuntimeSupport.Helpers.Logging.JsonLogMessageFormatter). Scope values are never allowed to
        /// use these names so that a scope entry can never overwrite/corrupt these reserved metadata fields.
        /// </summary>
        private static readonly HashSet<string> ReservedMessagePropertyNames = new HashSet<string>(StringComparer.Ordinal)
        {
            "timestamp",
            "level",
            "requestId",
            "tenantId",
            "traceId",
            "message",
            "errorType",
            "errorMessage",
            "stackTrace",
        };

        // Private fields
        private readonly string _categoryName;
        private readonly LambdaLoggerOptions _options;


        internal IExternalScopeProvider ScopeProvider { get; set; }

        // Constructor
        public LambdaILogger(string categoryName, LambdaLoggerOptions options)
        {
            _categoryName = categoryName;
            _options = options;
        }

        // ILogger methods
        public IDisposable BeginScope<TState>(TState state) => ScopeProvider?.Push(state) ?? new NoOpDisposable();

        public bool IsEnabled(LogLevel logLevel)
        {
            return (
                _options.Filter == null ||
                _options.Filter(_categoryName, logLevel));
        }

        /// <summary>
        /// The Log method called by the ILogger framework to log message to logger's target. In the Lambda case the formatted logging will be
        /// sent to the Amazon.Lambda.Core.LambdaLogger's Log method.
        /// </summary>
        /// <typeparam name="TState"></typeparam>
        /// <param name="logLevel"></param>
        /// <param name="eventId"></param>
        /// <param name="state"></param>
        /// <param name="exception"></param>
        /// <param name="formatter"></param>
        /// <exception cref="ArgumentNullException"></exception>
        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception exception, Func<TState, Exception, string> formatter)
        {
            if (formatter == null)
            {
                throw new ArgumentNullException(nameof(formatter));
            }

            if (!IsEnabled(logLevel))
            {
                return;
            }

            var lambdaLogLevel = ConvertLogLevel(logLevel);

            if (IsLambdaJsonFormatEnabled && state is IEnumerable<KeyValuePair<string, object>> structure)
            {
                string messageTemplate = null;
                var properties = new List<KeyValuePair<string, object>>();
                foreach (var property in structure)
                {
                    if (property is { Key: ORIGINAL_FORMAT_KEY, Value: string value })
                    {
                        messageTemplate = value;
                    }
                    else
                    {
                        properties.Add(property);
                    }
                }

                List<object> parameters;
                if (messageTemplate == null)
                {
                    messageTemplate = formatter.Invoke(state, exception);
                    parameters = new List<object>(GetPropertyValues(properties));
                }
                else
                {
                    parameters = new List<object>(OrderParametersByMessageTemplate(messageTemplate, properties));
                }

                // Append structured scope key/value pairs to the template and parameters so they
                // are emitted as named JSON properties by the Lambda JSON formatter.
                if (_options.IncludeScopes && ScopeProvider != null)
                {
                    // Names already claimed by the message template itself (explicit message properties) always win.
                    // Scope entries that collide with these names, or with each other, must never be allowed to
                    // silently corrupt the message or reserved JSON metadata fields written by the RuntimeSupport
                    // JSON formatter (e.g. "timestamp", "level", "message", ...).
                    var messagePropertyNames = ExtractTemplatePropertyNames(messageTemplate, out var templatePropertyCount);

                    // Preserves the order scope property names were first encountered, while allowing a later
                    // (i.e. more inner/nested) scope to overwrite the value of an earlier (outer) scope that used
                    // the same key. IExternalScopeProvider.ForEachScope invokes the callback from the outermost
                    // scope to the innermost scope, so later invocations here represent inner scopes.
                    var orderedScopeKeys = new List<string>();
                    var scopeValuesByKey = new Dictionary<string, object>(StringComparer.Ordinal);

                    ScopeProvider.ForEachScope((scope, list) =>
                    {
                        if (scope is IEnumerable<KeyValuePair<string, object>> scopeKvps)
                        {
                            foreach (var kvp in scopeKvps)
                            {
                                if (!IsSupportedScopeKey(kvp.Key) || messagePropertyNames.Contains(kvp.Key))
                                {
                                    continue;
                                }

                                if (!scopeValuesByKey.ContainsKey(kvp.Key))
                                {
                                    list.Add(kvp.Key);
                                }

                                // Overwrite with the latest value seen for this key so that, within a single
                                // scope's enumerable and across nested scopes, the innermost/last value wins.
                                scopeValuesByKey[kvp.Key] = kvp.Value;
                            }
                        }
                    }, orderedScopeKeys);

                    if (orderedScopeKeys.Count > 0)
                    {
                        // The JSON formatter binds arguments to placeholders by position, so line the state values up
                        // with the template's placeholders before appending scope values. Extra values (never bound by
                        // the formatter) are dropped. Missing values, e.g. literal braces in a message logged without
                        // arguments, are padded with null, which the formatter renders as the original placeholder
                        // text and omits from the JSON.
                        if (parameters.Count > templatePropertyCount)
                        {
                            parameters.RemoveRange(templatePropertyCount, parameters.Count - templatePropertyCount);
                        }
                        while (parameters.Count < templatePropertyCount)
                        {
                            parameters.Add(null);
                        }

                        var sb = new System.Text.StringBuilder(messageTemplate);
                        foreach (var key in orderedScopeKeys)
                        {
                            sb.Append($" {{{key}}}");
                            parameters.Add(scopeValuesByKey[key]);
                        }
                        messageTemplate = sb.ToString();
                    }
                }

                if (_options.IncludeCategory)
                {
                    // Unlike the text format, the JSON format otherwise drops the
                    // category entirely, so IncludeCategory has no effect. Prepend the
                    // category as literal text rather than a "{Category}" placeholder:
                    // a placeholder would be picked up by the formatter's positional
                    // argument detection and shift how the template's own {0}/{name}
                    // placeholders get matched to the caller's arguments.
                    messageTemplate = $"[{_categoryName}] " + messageTemplate;
                }

                Amazon.Lambda.Core.LambdaLogger.Log(lambdaLogLevel, exception, messageTemplate, parameters.ToArray());
            }
            else
            {
                var components = new List<string>(4);
                if (_options.IncludeLogLevel)
                {
                    components.Add($"[{logLevel}]");
                }

                GetScopeInformation(components);

                if (_options.IncludeCategory)
                {
                    components.Add($"{_categoryName}:");
                }
                if (_options.IncludeEventId)
                {
                    components.Add($"[{eventId}]:");
                }

                var text = formatter.Invoke(state, exception);
                components.Add(text);

                if (_options.IncludeException)
                {
                    components.Add($"{exception}");
                }
                if (_options.IncludeNewline)
                {
                    components.Add(Environment.NewLine);
                }

                var finalText = string.Join(" ", components);

                Amazon.Lambda.Core.LambdaLogger.Log(lambdaLogLevel, finalText);
            }
        }

        /// <summary>
        /// Determines whether a scope key can be safely appended as a "{key}" message-template placeholder
        /// and understood correctly by the Lambda RuntimeSupport JSON log formatter's message template parser.
        /// </summary>
        /// <remarks>
        /// The RuntimeSupport parser (Amazon.Lambda.RuntimeSupport.Helpers.Logging.AbstractLogMessageFormatter /
        /// MessageProperty) treats '{' and '}' as structural delimiters, an optional leading '@' as a directive
        /// that switches the value to JSON serialization, and the first ':' as the start of a .NET format string
        /// applied to the value. None of these characters can appear in the key without changing how the
        /// template is parsed or silently truncating/renaming the resulting JSON property. Keys containing
        /// whitespace are also rejected since they do not represent a well-formed identifier for a JSON
        /// property name. Unsupported keys are skipped entirely rather than sanitized/renamed to avoid
        /// introducing new collisions or misleading data.
        /// </remarks>
        /// <param name="key">The scope dictionary key to validate.</param>
        /// <returns>True if the key is safe to use as a message-template property name.</returns>
        private static bool IsSupportedScopeKey(string key)
        {
            if (string.IsNullOrEmpty(key) || key == "{OriginalFormat}")
            {
                return false;
            }

            if (ReservedMessagePropertyNames.Contains(key))
            {
                return false;
            }

            foreach (var c in key)
            {
                if (c == '{' || c == '}' || c == ':' || c == '@' || char.IsWhiteSpace(c))
                {
                    return false;
                }
            }

            return true;
        }

        /// <summary>
        /// Parses a message template to determine the set of message-property names it explicitly defines
        /// (e.g. "User {Name} logged in" defines the property name "Name"). Used to ensure scope values never
        /// override an explicit message property with the same name.
        /// </summary>
        /// <param name="messageTemplate">The message template to inspect.</param>
        /// <param name="propertyCount">The number of placeholders in the template, counting repeats.</param>
        /// <returns>The set of property names already used by the message template.</returns>
        private static HashSet<string> ExtractTemplatePropertyNames(string messageTemplate, out int propertyCount)
        {
            var names = new HashSet<string>(StringComparer.Ordinal);
            propertyCount = 0;

            if (string.IsNullOrEmpty(messageTemplate))
            {
                return names;
            }

            var inParameter = false;
            var possibleParameterOpen = false;
            int paramStartIdx = -1;

            for (int i = 0, l = messageTemplate.Length; i < l; i++)
            {
                var c = messageTemplate[i];
                if (c == '{')
                {
                    if (!inParameter && !possibleParameterOpen)
                    {
                        possibleParameterOpen = true;
                    }
                    else if (possibleParameterOpen)
                    {
                        // escaped "{{"
                        possibleParameterOpen = false;
                    }
                }
                else if (c == '}')
                {
                    if (inParameter || possibleParameterOpen)
                    {
                        if (paramStartIdx != -1)
                        {
                            var token = messageTemplate.Substring(paramStartIdx, i - paramStartIdx);
                            if (token.Length > 0 && token[0] == '@')
                            {
                                token = token.Substring(1);
                            }
                            var colonIdx = token.IndexOf(':');
                            if (colonIdx >= 0)
                            {
                                token = token.Substring(0, colonIdx);
                            }
                            names.Add(token.Trim());
                            propertyCount++;
                        }

                        inParameter = false;
                        possibleParameterOpen = false;
                        paramStartIdx = -1;
                    }
                }
                else if (possibleParameterOpen)
                {
                    paramStartIdx = i;
                    possibleParameterOpen = false;
                    inParameter = true;
                }
            }

            return names;
        }

        private static object[] OrderParametersByMessageTemplate(
            string messageTemplate,
            IReadOnlyList<KeyValuePair<string, object>> properties)
        {
            var templateProperties = ParseTemplateProperties(messageTemplate);
            if (templateProperties.Count == 0)
            {
                return GetPropertyValues(properties);
            }

            if (PropertiesMatchTemplateOrder(templateProperties, properties))
            {
                return GetPropertyValues(properties);
            }

            if (UsesPositionalArguments(templateProperties))
            {
                return GetPropertyValues(properties);
            }

            var parameters = new List<object>(Math.Max(templateProperties.Count, properties.Count));
            var consumedProperties = new bool[properties.Count];
            var propertyIndexes = new Dictionary<string, List<int>>(StringComparer.Ordinal);
            var propertyOccurrences = new Dictionary<string, int>(StringComparer.Ordinal);

            for (var i = 0; i < properties.Count; i++)
            {
                if (properties[i].Key == null)
                {
                    continue;
                }

                if (!propertyIndexes.TryGetValue(properties[i].Key, out var indexes))
                {
                    indexes = new List<int>();
                    propertyIndexes.Add(properties[i].Key, indexes);
                }

                indexes.Add(i);
            }

            foreach (var templateProperty in templateProperties)
            {
                var propertyName = GetStatePropertyName(templateProperty);
                if (!propertyIndexes.TryGetValue(propertyName, out var indexes) &&
                    (propertyName.Length <= 1 ||
                     (propertyName[0] != '@' && propertyName[0] != '$') ||
                     !propertyIndexes.TryGetValue(propertyName.Substring(1), out indexes)))
                {
                    // Keep the slot so a missing value cannot shift subsequent properties.
                    parameters.Add(null);
                    continue;
                }

                var matchedName = properties[indexes[0]].Key;
                propertyOccurrences.TryGetValue(matchedName, out var occurrence);
                propertyOccurrences[matchedName] = occurrence + 1;

                // A custom state can expose one value for a repeated placeholder. Reuse
                // that sole value; multiple same-name values are consumed in order.
                var propertyIndex = indexes.Count == 1
                    ? indexes[0]
                    : occurrence < indexes.Count ? indexes[occurrence] : -1;
                if (propertyIndex < 0)
                {
                    parameters.Add(null);
                    continue;
                }

                consumedProperties[propertyIndex] = true;
                parameters.Add(properties[propertyIndex].Value);
            }

            // Preserve state values that are not represented in the template. The JSON
            // formatter ignores trailing arguments, but custom LambdaLogger callbacks may
            // still inspect them.
            for (var i = 0; i < properties.Count; i++)
            {
                if (!consumedProperties[i])
                {
                    parameters.Add(properties[i].Value);
                }
            }

            return parameters.ToArray();
        }

        private static bool PropertiesMatchTemplateOrder(
            IReadOnlyList<string> templateProperties,
            IReadOnlyList<KeyValuePair<string, object>> properties)
        {
            if (templateProperties.Count != properties.Count)
            {
                return false;
            }

            for (var i = 0; i < templateProperties.Count; i++)
            {
                var propertyName = GetStatePropertyName(templateProperties[i]);
                if (string.Equals(properties[i].Key, propertyName, StringComparison.Ordinal))
                {
                    continue;
                }

                if (propertyName.Length <= 1 ||
                    (propertyName[0] != '@' && propertyName[0] != '$') ||
                    !string.Equals(properties[i].Key, propertyName.Substring(1), StringComparison.Ordinal))
                {
                    return false;
                }
            }

            return true;
        }

        private static object[] GetPropertyValues(IReadOnlyList<KeyValuePair<string, object>> properties)
        {
            var parameters = new object[properties.Count];
            for (var i = 0; i < properties.Count; i++)
            {
                parameters[i] = properties[i].Value;
            }

            return parameters;
        }

        private static IReadOnlyList<string> ParseTemplateProperties(string messageTemplate)
        {
            if (MESSAGE_TEMPLATE_PARSE_CACHE.TryGetValue(messageTemplate, out var cachedProperties))
            {
                return cachedProperties;
            }

            var properties = new List<string>();
            var parserState = LogFormatParserState.InMessage;
            var propertyStartIndex = -1;

            for (var i = 0; i < messageTemplate.Length; i++)
            {
                switch (messageTemplate[i])
                {
                    case '{':
                        if (parserState == LogFormatParserState.InMessage)
                        {
                            parserState = LogFormatParserState.PossiblePropertyOpen;
                        }
                        else if (parserState == LogFormatParserState.PossiblePropertyOpen)
                        {
                            // Escaped "{{" is message text, not a property.
                            parserState = LogFormatParserState.InMessage;
                        }
                        break;
                    case '}':
                        if (parserState != LogFormatParserState.InMessage)
                        {
                            if (propertyStartIndex >= 0)
                            {
                                properties.Add(messageTemplate.Substring(propertyStartIndex, i - propertyStartIndex));
                            }

                            parserState = LogFormatParserState.InMessage;
                            propertyStartIndex = -1;
                        }
                        break;
                    default:
                        if (parserState == LogFormatParserState.PossiblePropertyOpen)
                        {
                            propertyStartIndex = i;
                            parserState = LogFormatParserState.InProperty;
                        }
                        break;
                }
            }

            var parsedProperties = properties.AsReadOnly();
            if (MESSAGE_TEMPLATE_PARSE_CACHE.Count < MESSAGE_TEMPLATE_PARSE_CACHE_MAXSIZE)
            {
                MESSAGE_TEMPLATE_PARSE_CACHE.TryAdd(messageTemplate, parsedProperties);
            }

            return parsedProperties;
        }

        private static string GetStatePropertyName(string templateProperty)
        {
            var delimiterIndex = templateProperty.IndexOfAny(PROPERTY_NAME_DELIMITERS);
            var propertyName = delimiterIndex >= 0
                ? templateProperty.Substring(0, delimiterIndex)
                : templateProperty;
            return propertyName.Trim();
        }

        private static bool UsesPositionalArguments(IReadOnlyList<string> templateProperties)
        {
            var minimumPosition = int.MaxValue;
            var maximumPosition = int.MinValue;
            var positions = new HashSet<int>();

            foreach (var templateProperty in templateProperties)
            {
                var propertyName = templateProperty;
                if (propertyName.Length > 0 && propertyName[0] == '@')
                {
                    propertyName = propertyName.Substring(1);
                }

                var formatDelimiterIndex = propertyName.IndexOf(':');
                if (formatDelimiterIndex >= 0)
                {
                    propertyName = propertyName.Substring(0, formatDelimiterIndex);
                }

                if (!int.TryParse(propertyName.Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, out var position))
                {
                    return false;
                }

                positions.Add(position);
                minimumPosition = Math.Min(minimumPosition, position);
                maximumPosition = Math.Max(maximumPosition, position);
            }

            return minimumPosition == 0 && positions.Count == maximumPosition + 1;
        }

        private static Amazon.Lambda.Core.LogLevel ConvertLogLevel(LogLevel logLevel)
        {
            switch (logLevel)
            {
                case LogLevel.Trace:
                    return Amazon.Lambda.Core.LogLevel.Trace;
                case LogLevel.Debug:
                    return Amazon.Lambda.Core.LogLevel.Debug;
                case LogLevel.Information:
                    return Amazon.Lambda.Core.LogLevel.Information;
                case LogLevel.Warning:
                    return Amazon.Lambda.Core.LogLevel.Warning;
                case LogLevel.Error:
                    return Amazon.Lambda.Core.LogLevel.Error;
                case LogLevel.Critical:
                    return Amazon.Lambda.Core.LogLevel.Critical;
                default:
                    return Amazon.Lambda.Core.LogLevel.Information;
            }
        }

        private void GetScopeInformation(List<string> logMessageComponents)
        {
            var scopeProvider = ScopeProvider;

            if (_options.IncludeScopes && scopeProvider != null)
            {
                var initialCount = logMessageComponents.Count;

                scopeProvider.ForEachScope((scope, list) =>
                {
                    list.Add(scope.ToString());
                }, (logMessageComponents));

                if (logMessageComponents.Count > initialCount)
                {
                    logMessageComponents.Add("=>");
                }
            }
        }

        private bool IsLambdaJsonFormatEnabled
        {
            get
            {
                return string.Equals(Environment.GetEnvironmentVariable("AWS_LAMBDA_LOG_FORMAT"), "JSON", StringComparison.InvariantCultureIgnoreCase);
            }
        }

        private enum LogFormatParserState : byte
        {
            InMessage,
            PossiblePropertyOpen,
            InProperty
        }

        // Private classes	       
        private class NoOpDisposable : IDisposable
        {
            public void Dispose()
            {
            }
        }

    }
}
