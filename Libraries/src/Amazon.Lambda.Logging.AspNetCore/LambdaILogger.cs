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
                    parameters = GetPropertyValues(properties);
                }
                else
                {
                    parameters = OrderParametersByMessageTemplate(messageTemplate, properties);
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
            var tokens = ParseTemplateTokens(messageTemplate);
            propertyCount = tokens.Count;

            var names = new HashSet<string>(StringComparer.Ordinal);
            foreach (var token in tokens)
            {
                names.Add(GetRuntimeSupportPropertyName(token));
            }

            return names;
        }

        /// <summary>
        /// Returns the state values in the order the JSON formatter needs them. The RuntimeSupport JSON formatter
        /// pairs template placeholders with arguments by position, but nothing guarantees a state enumerates its
        /// values in template order. ASP.NET Core's "Request starting" log is one that doesn't. When every
        /// placeholder name is found in the state, the values are reordered to follow the template. Otherwise
        /// the state order is kept, which still binds correctly for custom states whose keys don't match the
        /// placeholder names but whose values are already in template order.
        /// </summary>
        private static List<object> OrderParametersByMessageTemplate(
            string messageTemplate,
            IReadOnlyList<KeyValuePair<string, object>> properties)
        {
            var tokens = ParseTemplateTokens(messageTemplate);

            // Positional templates such as "{1} before {0}" are bound by number rather than position,
            // so the state order must be kept for them.
            if (tokens.Count == 0 || IsPositionalTemplate(tokens) || MatchesTemplateOrder(tokens, properties))
            {
                return GetPropertyValues(properties);
            }

            // Index the state positions for each key. A key can appear more than once in a custom state.
            var indexesByKey = new Dictionary<string, List<int>>(StringComparer.Ordinal);
            for (var i = 0; i < properties.Count; i++)
            {
                var key = properties[i].Key;
                if (key == null)
                {
                    continue;
                }

                if (!indexesByKey.TryGetValue(key, out var indexes))
                {
                    indexes = new List<int>();
                    indexesByKey.Add(key, indexes);
                }

                indexes.Add(i);
            }

            var ordered = new List<object>(properties.Count);
            var consumed = new bool[properties.Count];
            var occurrences = new Dictionary<string, int>(StringComparer.Ordinal);
            foreach (var token in tokens)
            {
                if (!TryGetStateIndexes(indexesByKey, GetStateKey(token), out var indexes, out var matchedKey))
                {
                    return GetPropertyValues(properties);
                }

                // A repeated placeholder takes the key's values in order and reuses the last one when the state
                // has fewer values than the template has occurrences.
                occurrences.TryGetValue(matchedKey, out var occurrence);
                occurrences[matchedKey] = occurrence + 1;
                var index = indexes[Math.Min(occurrence, indexes.Count - 1)];

                consumed[index] = true;
                ordered.Add(properties[index].Value);
            }

            // Keep any state values the template doesn't use after the placeholder values, as the state order
            // path does. The JSON formatter ignores them.
            for (var i = 0; i < properties.Count; i++)
            {
                if (!consumed[i])
                {
                    ordered.Add(properties[i].Value);
                }
            }

            return ordered;
        }

        /// <summary>
        /// True when the state keys already follow the template's placeholders one for one, which is the normal
        /// case for states created by Microsoft.Extensions.Logging. Lets the common case skip reordering.
        /// </summary>
        private static bool MatchesTemplateOrder(
            IReadOnlyList<string> tokens,
            IReadOnlyList<KeyValuePair<string, object>> properties)
        {
            if (tokens.Count != properties.Count)
            {
                return false;
            }

            for (var i = 0; i < tokens.Count; i++)
            {
                var key = GetStateKey(tokens[i]);
                var stateKey = properties[i].Key;
                if (!string.Equals(stateKey, key, StringComparison.Ordinal) &&
                    !(HasDirectivePrefix(key) && string.Equals(stateKey, key.Substring(1), StringComparison.Ordinal)))
                {
                    return false;
                }
            }

            return true;
        }

        /// <summary>
        /// Looks up the state positions for a placeholder's key. A key with a leading "@" or "$" directive also
        /// matches a state key without it, since custom states may name the value without the directive.
        /// </summary>
        private static bool TryGetStateIndexes(
            Dictionary<string, List<int>> indexesByKey,
            string key,
            out List<int> indexes,
            out string matchedKey)
        {
            if (indexesByKey.TryGetValue(key, out indexes))
            {
                matchedKey = key;
                return true;
            }

            if (HasDirectivePrefix(key) && indexesByKey.TryGetValue(key.Substring(1), out indexes))
            {
                matchedKey = key.Substring(1);
                return true;
            }

            matchedKey = null;
            return false;
        }

        private static List<object> GetPropertyValues(IReadOnlyList<KeyValuePair<string, object>> properties)
        {
            var values = new List<object>(properties.Count);
            foreach (var property in properties)
            {
                values.Add(property.Value);
            }

            return values;
        }

        /// <summary>
        /// Parses the placeholders of a message template, in order, returning the text between each pair of
        /// braces (e.g. "@Payload:j" for "{@Payload:j}"). Uses the same rules as the RuntimeSupport parser
        /// (Amazon.Lambda.RuntimeSupport.Helpers.Logging.AbstractLogMessageFormatter.ParseProperties), so the
        /// placeholders found here are the ones the JSON formatter binds arguments to by position. Results are
        /// cached per template, up to a fixed number of templates.
        /// </summary>
        private static IReadOnlyList<string> ParseTemplateTokens(string messageTemplate)
        {
            if (string.IsNullOrEmpty(messageTemplate))
            {
                return Array.Empty<string>();
            }

            if (MESSAGE_TEMPLATE_PARSE_CACHE.TryGetValue(messageTemplate, out var cachedTokens))
            {
                return cachedTokens;
            }

            var tokens = new List<string>();
            var parserState = LogFormatParserState.InMessage;
            var tokenStartIndex = -1;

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
                            if (tokenStartIndex >= 0)
                            {
                                tokens.Add(messageTemplate.Substring(tokenStartIndex, i - tokenStartIndex));
                            }

                            parserState = LogFormatParserState.InMessage;
                            tokenStartIndex = -1;
                        }
                        break;
                    default:
                        if (parserState == LogFormatParserState.PossiblePropertyOpen)
                        {
                            tokenStartIndex = i;
                            parserState = LogFormatParserState.InProperty;
                        }
                        break;
                }
            }

            var parsedTokens = tokens.AsReadOnly();
            if (MESSAGE_TEMPLATE_PARSE_CACHE.Count < MESSAGE_TEMPLATE_PARSE_CACHE_MAXSIZE)
            {
                MESSAGE_TEMPLATE_PARSE_CACHE.TryAdd(messageTemplate, parsedTokens);
            }

            return parsedTokens;
        }

        /// <summary>
        /// The property name RuntimeSupport's MessageProperty gives a placeholder: a leading "@" directive is
        /// removed and the name ends at the first ":" format delimiter.
        /// </summary>
        private static string GetRuntimeSupportPropertyName(string token)
        {
            if (token[0] == '@')
            {
                token = token.Substring(1);
            }

            var formatIndex = token.IndexOf(':');
            return (formatIndex >= 0 ? token.Substring(0, formatIndex) : token).Trim();
        }

        /// <summary>
        /// The state key Microsoft.Extensions.Logging uses for a placeholder: the text before any "," alignment
        /// or ":" format suffix. A leading "@" or "$" directive is kept, since that is part of the key MEL creates.
        /// </summary>
        private static string GetStateKey(string token)
        {
            var delimiterIndex = token.IndexOfAny(PROPERTY_NAME_DELIMITERS);
            return (delimiterIndex >= 0 ? token.Substring(0, delimiterIndex) : token).Trim();
        }

        private static bool HasDirectivePrefix(string key)
        {
            return key.Length > 1 && (key[0] == '@' || key[0] == '$');
        }

        /// <summary>
        /// True for templates RuntimeSupport treats as positional: every placeholder is a number and together they
        /// cover 0 through n-1, such as "{1} before {0}". RuntimeSupport binds these by number, not position.
        /// </summary>
        private static bool IsPositionalTemplate(IReadOnlyList<string> tokens)
        {
            var positions = new HashSet<int>();
            var maxPosition = -1;
            foreach (var token in tokens)
            {
                if (!int.TryParse(GetRuntimeSupportPropertyName(token), NumberStyles.Integer, CultureInfo.InvariantCulture, out var position) ||
                    position < 0)
                {
                    return false;
                }

                positions.Add(position);
                maxPosition = Math.Max(maxPosition, position);
            }

            return positions.Count == maxPosition + 1;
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
