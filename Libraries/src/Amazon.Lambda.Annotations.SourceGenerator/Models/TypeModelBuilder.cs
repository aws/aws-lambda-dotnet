using System.Collections.Generic;
using System.Collections.Immutable;
using System.Linq;
using System.Text;
using Microsoft.CodeAnalysis;

namespace Amazon.Lambda.Annotations.SourceGenerator.Models
{
    /// <summary>
    /// <see cref="TypeModel"/> builder.
    /// </summary>
    public static class TypeModelBuilder
    {
        private static readonly SymbolDisplayFormat GlobalNamespaceIncludedFormat =
            SymbolDisplayFormat.CSharpErrorMessageFormat.WithGlobalNamespaceStyle(SymbolDisplayGlobalNamespaceStyle.Included);

        public static TypeModel Build(ITypeSymbol symbol, GeneratorExecutionContext context)
        {
            return Build(symbol, context, null);
        }

        /// <summary>
        /// Builds a <see cref="TypeModel"/> for a type that is referenced from code generated in <paramref name="generatedNamespace"/>.
        /// Any type (including type arguments) whose root namespace would be shadowed by a member of
        /// <paramref name="generatedNamespace"/> or one of its containing namespaces is qualified with <c>global::</c>.
        /// </summary>
        public static TypeModel Build(ITypeSymbol symbol, GeneratorExecutionContext context, INamespaceSymbol generatedNamespace)
        {
            // A source symbol's namespace only lists members declared in source. Use the compilation namespace so
            // namespaces contributed by referenced assemblies (for example a shared Acme.Common library) are also seen.
            if (generatedNamespace != null)
                generatedNamespace = context.Compilation.GetCompilationNamespace(generatedNamespace) ?? generatedNamespace;

            bool isGenericType;
            if (symbol is INamedTypeSymbol)
                isGenericType = ((INamedTypeSymbol)symbol)?.IsGenericType ?? false;
            else
                isGenericType = false;

            IList<TypeModel> typeArguments;
            if (symbol is INamedTypeSymbol)
                typeArguments = ((INamedTypeSymbol)symbol)?.TypeArguments.Select(arg => Build(arg, context, generatedNamespace)).ToList();
            else
                typeArguments = new List<TypeModel>();

            bool isEnumerable;
            if (symbol is INamedTypeSymbol)
                isEnumerable = ((INamedTypeSymbol)symbol)?.Interfaces.Any(it => it.Equals(context.Compilation.GetTypeByMetadataName(TypeFullNames.IEnumerable), SymbolEqualityComparer.Default)) ?? false;
            else if (symbol is IDynamicTypeSymbol)
                isEnumerable = ((IDynamicTypeSymbol)symbol)?.Interfaces.Any(it => it.Equals(context.Compilation.GetTypeByMetadataName(TypeFullNames.IEnumerable), SymbolEqualityComparer.Default)) ?? false;
            else
                isEnumerable = false;

            var model = new TypeModel
            {
                Name = symbol.Name,
                FullName = GetFullName(symbol, generatedNamespace),
                IsValueType = symbol.IsValueType,
                IsGenericType = isGenericType,
                TypeArguments = typeArguments,
                IsEnumerable = isEnumerable,
                HasNullableAnnotations = symbol.NullableAnnotation == NullableAnnotation.Annotated
            };

            return model;
        }

        /// <summary>
        /// Returns the display name of <paramref name="symbol"/>, adding <c>global::</c> only in front of the types whose
        /// root namespace (or, for types in the global namespace, whose name) is shadowed when referenced from
        /// <paramref name="generatedNamespace"/>. When nothing is shadowed the result is identical to
        /// <see cref="ISymbol.ToDisplayString(SymbolDisplayFormat)"/>, so existing generated code is unchanged.
        /// </summary>
        private static string GetFullName(ITypeSymbol symbol, INamespaceSymbol generatedNamespace)
        {
            var fullName = symbol.ToDisplayString();
            if (generatedNamespace == null || generatedNamespace.IsGlobalNamespace)
                return fullName;

            var parts = symbol.ToDisplayParts(GlobalNamespaceIncludedFormat);
            var builder = new StringBuilder();
            var qualified = false;
            for (var i = 0; i < parts.Length; i++)
            {
                if (parts[i].Kind == SymbolDisplayPartKind.Keyword && parts[i].ToString() == "global"
                    && i + 2 < parts.Length && parts[i + 1].ToString() == "::")
                {
                    if (RequiresGlobalQualifier(parts, i + 2, generatedNamespace))
                    {
                        builder.Append("global::");
                        qualified = true;
                    }

                    i++; // Skip the "::" part.
                    continue;
                }

                builder.Append(parts[i].ToString());
            }

            return qualified ? builder.ToString() : fullName;
        }

        private static bool RequiresGlobalQualifier(ImmutableArray<SymbolDisplayPart> parts, int rootIndex, INamespaceSymbol generatedNamespace)
        {
            // Use the symbol name rather than the display text, which may be an escaped identifier.
            var rootName = parts[rootIndex].Symbol?.Name ?? parts[rootIndex].ToString();

            // The generator templates compare System and Amazon.Lambda type names as plain strings
            // (for example TypeFullNames.ILambdaContext or the Task<T> prefix) and emit several of them without
            // a qualifier, so keep those names unchanged.
            if (rootName == "System")
                return false;
            if (rootName == "Amazon" && rootIndex + 2 < parts.Length && parts[rootIndex + 2].ToString() == "Lambda")
                return false;

            for (var scope = generatedNamespace; scope != null && !scope.IsGlobalNamespace; scope = scope.ContainingNamespace)
            {
                if (scope.GetMembers(rootName).Any())
                    return true;
            }

            return false;
        }
    }
}