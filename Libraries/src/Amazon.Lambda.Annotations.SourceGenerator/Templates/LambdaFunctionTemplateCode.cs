using Amazon.Lambda.Annotations.SourceGenerator.Models;
using System.Collections.Generic;
using System.Linq;
using System.Security;
using System.Text;
using YamlDotNet.Core.Tokens;

namespace Amazon.Lambda.Annotations.SourceGenerator.Templates
{
    public partial class LambdaFunctionTemplate
    {
        private readonly LambdaFunctionModel _model;

        public LambdaFunctionTemplate(LambdaFunctionModel model)
        {
            _model = model;
        }

        private List<string> GetClassDocumentation()
        {
            // Provide a class-level XMLDoc summary so the generated handler class does not trigger
            // CS1591 ("Missing XML comment for publicly visible type or member") when the consuming
            // project enables <GenerateDocumentationFile>true</GenerateDocumentationFile>.
            var lambdaMethod = _model.LambdaMethod;
            return new List<string>
            {
                "/// <summary>",
                $"/// The generated Lambda function handler for <see cref=\"{lambdaMethod.ContainingType.FullName}\"/>.",
                "/// </summary>"
            };
        }

        private List<string> GetMethodDocumentation()
        {
            var lambdaMethod = _model.LambdaMethod;
            var generatedMethod = _model.GeneratedMethod;
            var docStringlines = new List<string>
            {
                "/// <summary>"
            };
            // The user's method is written with <c> because a cref to it is looked up on the generated class, where it either
            // can't be resolved (CS1574) or refers to the generated method itself. Generic types contain '<' and '>', so the
            // parameter types have to be escaped.
            if (lambdaMethod.Parameters.Any())
            {
                var parameterTypes = SecurityElement.Escape(string.Join(", ", lambdaMethod.Parameters.Select(p => p.Type.FullName)));
                docStringlines.Add($"/// The generated Lambda function handler for <c>{lambdaMethod.Name}({parameterTypes})</c>");
            }
            else
            {
                docStringlines.Add($"/// The generated Lambda function handler for <c>{lambdaMethod.Name}</c>");
            }
            docStringlines.Add("/// </summary>");

            foreach (var parameter in generatedMethod.Parameters)
            {
                docStringlines.Add($"/// <param name=\"{parameter.Name}\">{parameter.Documentation}</param>");
            }

            docStringlines.Add("/// <returns>Result of the Lambda function execution</returns>");

            return docStringlines;
        }
    }
}