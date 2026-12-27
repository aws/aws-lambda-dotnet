using System.Diagnostics.CodeAnalysis;

using Microsoft.AspNetCore.Hosting;

namespace Amazon.Lambda.AspNetCoreServer
{
    /// <summary>
    /// VPCLatticeFunction is the base class that is implemented in an ASP.NET Core Web API exposed
    /// as a target of an Amazon VPC Lattice target group using the V2 Lambda event structure. The
    /// derived class implements the Init method similar to Main function in ASP.NET Core and
    /// provides a typed Startup. The function handler for the Lambda function will point to this
    /// base class FunctionHandlerAsync method.
    /// </summary>
    /// <typeparam name="TStartup">The type containing the startup methods for the application.</typeparam>
    public abstract class VPCLatticeFunction<[DynamicallyAccessedMembers(DynamicallyAccessedMemberTypes.PublicMethods | DynamicallyAccessedMemberTypes.PublicConstructors)] TStartup> : VPCLatticeFunction where TStartup : class
    {
        /// <summary>
        /// Default constructor. The ASP.NET Core framework will be initialized as part of the
        /// construction.
        /// </summary>
        protected VPCLatticeFunction()
            : base()
        {
        }

        /// <summary>
        /// Constructor that configures when the ASP.NET Core framework will be initialized.
        /// </summary>
        /// <param name="startupMode">Configure when the ASP.NET Core framework will be initialized</param>
        protected VPCLatticeFunction(StartupMode startupMode)
            : base(startupMode)
        {
        }

        /// <inheritdoc/>
        protected override void Init(IWebHostBuilder builder)
        {
            builder.UseStartup<TStartup>();
        }
    }
}
