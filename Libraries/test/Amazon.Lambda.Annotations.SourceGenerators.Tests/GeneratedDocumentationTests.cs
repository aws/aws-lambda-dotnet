// Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
// SPDX-License-Identifier: Apache-2.0

using System;
using System.IO;
using System.Linq;
using Microsoft.CodeAnalysis;
using Microsoft.CodeAnalysis.CSharp;
using Xunit;

namespace Amazon.Lambda.Annotations.SourceGenerators.Tests
{
    /// <summary>
    /// Compiles generated handlers the way a project with GenerateDocumentationFile enabled does, and verifies that the
    /// XML documentation comments the generator emits do not produce compiler warnings.
    /// </summary>
    public class GeneratedDocumentationTests
    {
        private const string UserSource = @"
using System.Collections.Generic;
using Amazon.Lambda.Annotations;
using Amazon.Lambda.Annotations.APIGateway;
using Amazon.Lambda.Core;
using Microsoft.Extensions.DependencyInjection;

[assembly: LambdaSerializer(typeof(Amazon.Lambda.Serialization.SystemTextJson.DefaultLambdaJsonSerializer))]

namespace TestApp
{
    public class Processor<TMessage, THandler> { }

    [LambdaStartup]
    public class Startup
    {
        public void ConfigureServices(IServiceCollection services) { }
    }

    public class Functions
    {
        [LambdaFunction]
        public void GenericService(string message, ILambdaContext context, [FromServices] Processor<string, List<int>> processor) { }

        [LambdaFunction]
        [HttpApi(LambdaHttpMethod.Get, ""/generic"")]
        public void GenericQuery([FromQuery] IEnumerable<string> names, ILambdaContext context) { }

        [LambdaFunction]
        [HttpApi(LambdaHttpMethod.Get, ""/add"")]
        public int Add([FromQuery] int x, [FromQuery] int y) => x + y;

        [LambdaFunction]
        public void TupleArgument((int A, string B) value, ILambdaContext context) { }

        [LambdaFunction]
        public void NoParameters() { }
    }
}
";

        [Fact]
        public void GeneratedHandlers_CompileWithoutWarnings()
        {
            // The generator only runs when the source file is inside a project directory and writes the
            // serverless.template there, so use an isolated temporary project directory.
            var projectDirectory = Path.Combine(Path.GetTempPath(), "GeneratedDocumentationTests-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(projectDirectory);
            File.WriteAllText(Path.Combine(projectDirectory, "TestApp.csproj"), "<Project Sdk=\"Microsoft.NET.Sdk\"></Project>");
            var sourcePath = Path.Combine(projectDirectory, "Functions.cs");
            File.WriteAllText(sourcePath, UserSource);

            // Documentation comments are only checked in Diagnose mode, which is what GenerateDocumentationFile turns on.
            var parseOptions = new CSharpParseOptions(LanguageVersion.Latest, DocumentationMode.Diagnose);
            var references = ((string)AppContext.GetData("TRUSTED_PLATFORM_ASSEMBLIES"))
                .Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
                .Select(path => MetadataReference.CreateFromFile(path));
            var compilation = CSharpCompilation.Create(
                "GeneratedDocumentationTests",
                new[] { CSharpSyntaxTree.ParseText(UserSource, parseOptions, sourcePath) },
                references,
                new CSharpCompilationOptions(OutputKind.DynamicallyLinkedLibrary));

            CSharpGeneratorDriver
                .Create(new[] { new SourceGenerator.Generator() }, parseOptions: parseOptions)
                .RunGeneratorsAndUpdateCompilation(compilation, out var outputCompilation, out _);

            Directory.Delete(projectDirectory, recursive: true);

            var generatedTrees = outputCompilation.SyntaxTrees.Except(compilation.SyntaxTrees).ToList();
            Assert.Equal(5, generatedTrees.Count);

            var warnings = outputCompilation.GetDiagnostics()
                .Where(d => d.Severity >= DiagnosticSeverity.Warning && generatedTrees.Contains(d.Location.SourceTree))
                .ToList();
            Assert.True(warnings.Count == 0, "Generated code produced warnings:\n" + string.Join("\n", warnings));
        }
    }
}
