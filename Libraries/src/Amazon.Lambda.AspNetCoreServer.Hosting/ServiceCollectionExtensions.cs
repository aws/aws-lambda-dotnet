using Amazon.Lambda.AspNetCoreServer.Hosting;
using Amazon.Lambda.AspNetCoreServer.Internal;
using Amazon.Lambda.AspNetCoreServer.Hosting.Internal;
using Amazon.Lambda.Core;
using Amazon.Lambda.Serialization.SystemTextJson;
using Microsoft.Extensions.DependencyInjection.Extensions;
using System.Text.Json.Serialization;
using System.Diagnostics.CodeAnalysis;

namespace Microsoft.Extensions.DependencyInjection
{
    /// <summary>
    /// Enum for the possible event sources that will send HTTP request into the ASP.NET Core Lambda function.
    /// </summary>
    public enum LambdaEventSource 
    {
        /// <summary>
        /// API Gateway REST API
        /// </summary>
        RestApi, 

        /// <summary>
        /// API Gateway HTTP API
        /// </summary>
        HttpApi, 

        /// <summary>
        /// ELB Application Load Balancer
        /// </summary>
        ApplicationLoadBalancer,

        /// <summary>
        /// API Gateway WebSocket API
        /// </summary>
        WebsocketApi,

        /// <summary>
        /// Amazon VPC Lattice target group using the V2 Lambda event structure
        /// </summary>
        VPCLattice
    }

    /// <summary>
    /// Extension methods to IServiceCollection. 
    /// </summary>
    public static class ServiceCollectionExtensions
    {
        /// <summary>
        /// Add the ability to run the ASP.NET Core Lambda function in AWS Lambda. If the project is not running in Lambda 
        /// this method will do nothing allowing the normal Kestrel webserver to host the application.
        /// </summary>
        /// <param name="services"></param>
        /// <param name="eventSource"></param>
        /// <returns></returns>
        [System.Diagnostics.CodeAnalysis.RequiresUnreferencedCode("For Native AOT the overload passing in a SourceGeneratorLambdaJsonSerializer instance must be used to avoid reflection with JSON serialization.")]
        public static IServiceCollection AddAWSLambdaHosting(this IServiceCollection services, LambdaEventSource eventSource)
        {
            // Not running in Lambda so exit and let Kestrel be the web server
            return services.AddAWSLambdaHosting(eventSource, (Action<HostingOptions>?)null);
        }

        /// <summary>
        /// Add the ability to run the ASP.NET Core Lambda function in AWS Lambda. If the project is not running in Lambda 
        /// this method will do nothing allowing the normal Kestrel webserver to host the application.
        /// </summary>
        /// <param name="services"></param>
        /// <param name="eventSource"></param>
        /// <param name="configure"></param>
        /// <returns></returns>
        [System.Diagnostics.CodeAnalysis.RequiresUnreferencedCode("For Native AOT the overload passing in a SourceGeneratorLambdaJsonSerializer instance must be used to avoid reflection with JSON serialization.")]
        public static IServiceCollection AddAWSLambdaHosting(this IServiceCollection services, LambdaEventSource eventSource, Action<HostingOptions>? configure = null)
        {
            if (TryLambdaSetup(services, eventSource, configure, out var hostingOptions))
            {
                services.TryAddSingleton<ILambdaSerializer>(hostingOptions!.Serializer ?? new DefaultLambdaJsonSerializer());
            }

            return services;
        }

        /// <summary>
        /// Add the ability to run the ASP.NET Core Lambda function in AWS Lambda. If the project is not running in Lambda 
        /// this method will do nothing allowing the normal Kestrel webserver to host the application.
        /// </summary>
        /// <param name="services"></param>
        /// <param name="eventSource"></param>
        /// <param name="serializer"></param>
        /// <param name="configure"></param>
        /// <returns></returns>
        public static IServiceCollection AddAWSLambdaHosting<[DynamicallyAccessedMembers(DynamicallyAccessedMemberTypes.PublicConstructors)] T>(this IServiceCollection services, LambdaEventSource eventSource, SourceGeneratorLambdaJsonSerializer<T> serializer, Action<HostingOptions>? configure = null)
            where T : JsonSerializerContext
        {
            if(TryLambdaSetup(services, eventSource, configure, out var hostingOptions))
            {
                var localSerializer = serializer ?? hostingOptions!.Serializer;
                if (localSerializer == null)
                    throw new ArgumentNullException(nameof(serializer));

                services.TryAddSingleton<ILambdaSerializer>(localSerializer);
            }

            return services;
        }

        /// <summary>
        /// Adds a <see cref="HttpRequestMessage"/>> that will be used to invoke
        /// Routes in your lambda function in order to initialize the ASP.NET Core and Lambda pipelines
        /// during <see cref="Amazon.Lambda.Core.SnapshotRestore.RegisterBeforeSnapshot"/>.  This improves the performance gains
        /// offered by SnapStart.
        /// <para />
        /// <paramref name="beforeSnapStartRequest"/> must have a relative
        /// <see cref="HttpRequestMessage.RequestUri"/> and the <see cref="HttpRequestMessage.Content"/> only supports
        /// text based payload.
        /// <para />.
        /// Be aware that this will invoke your applications function handler code
        /// multiple times so that .NET runtime sees this code is a hot path and should be optimized.
        /// <para />
        /// When the function handler is called as part of SnapStart warm up, the instance will use a
        /// mock <see cref="ILambdaContext"/>, which will not be fully populated.
        /// <para />
        /// This method automatically registers with <see cref="Amazon.Lambda.Core.SnapshotRestore.RegisterBeforeSnapshot"/>.
        /// <para />
        /// This method can be called multiple times to register additional urls.
        /// <para />
        /// Example:
        /// <para />
        /// <code>
        /// <![CDATA[
        /// // Example Minimal Api
        /// var builder = WebApplication.CreateSlimBuilder(args);
        ///
        /// builder.Services.AddAWSLambdaHosting(LambdaEventSource.HttpApi);
        /// 
        /// // Initialize asp.net pipeline before Snapshot
        /// builder.Services.AddAWSLambdaBeforeSnapshotRequest(
        ///     new HttpRequestMessage(HttpMethod.Get, "/test")
        /// );
        /// 
        /// var app = builder.Build();
        /// 
        /// app.MapGet("/test", () => "Success");
        /// 
        /// app.Run(); 
        /// ]]>
        /// </code>
        /// </summary>
        /// <param name="services"></param>
        /// <param name="beforeSnapStartRequest"></param>
        public static IServiceCollection AddAWSLambdaBeforeSnapshotRequest(this IServiceCollection services, HttpRequestMessage beforeSnapStartRequest)
        {
            services.AddSingleton(new GetBeforeSnapshotRequestsCollector
            {
                Request = beforeSnapStartRequest
            });

            return services;
        }

        private static bool TryLambdaSetup(IServiceCollection services, LambdaEventSource eventSource, Action<HostingOptions>? configure, out HostingOptions? hostingOptions)
        {
            hostingOptions = null;

            // Not running in Lambda so exit and let Kestrel be the web server
            if (string.IsNullOrEmpty(Environment.GetEnvironmentVariable("AWS_LAMBDA_FUNCTION_NAME")))
                return false;

            hostingOptions = new HostingOptions();

            if (configure != null)
                configure.Invoke(hostingOptions);

            // Register HostingOptions as singleton in service provider
            services.TryAddSingleton(hostingOptions);

            var serverType = eventSource switch
            {
                LambdaEventSource.HttpApi => typeof(APIGatewayHttpApiV2LambdaRuntimeSupportServer),
                LambdaEventSource.RestApi => typeof(APIGatewayRestApiLambdaRuntimeSupportServer),
                LambdaEventSource.ApplicationLoadBalancer => typeof(ApplicationLoadBalancerLambdaRuntimeSupportServer),
                LambdaEventSource.WebsocketApi => typeof(APIGatewayWebsocketApiLambdaRuntimeSupportServer),
                LambdaEventSource.VPCLattice => typeof(VPCLatticeLambdaRuntimeSupportServer),
                _ => throw new ArgumentException($"Event source type {eventSource} unknown")
            };

            Utilities.EnsureLambdaServerRegistered(services, serverType);

            return true;
        }
    }
}
