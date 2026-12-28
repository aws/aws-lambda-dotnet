using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Net;
using System.Security.Claims;

using Microsoft.AspNetCore.Http.Features;
using Microsoft.AspNetCore.Http.Features.Authentication;
using Microsoft.Extensions.Logging;

using Amazon.Lambda.AspNetCoreServer.Internal;
using Amazon.Lambda.Core;
using Amazon.Lambda.Core.ResponseStreaming;
using Amazon.Lambda.VPCLatticeEvents;

namespace Amazon.Lambda.AspNetCoreServer
{
    /// <summary>
    /// VPCLatticeFunction is the base class for Lambda functions hosting the ASP.NET Core framework
    /// and exposed as a target of an Amazon VPC Lattice target group using the V2 Lambda event
    /// structure.
    ///
    /// The derived class implements the Init method similar to Main function in ASP.NET Core. The
    /// function handler for the Lambda function will point to this base class FunctionHandlerAsync
    /// method.
    ///
    /// The authenticated caller identity that VPC Lattice puts in the event request context is
    /// exposed through HttpContext.User, so [Authorize] and policy checks can use the caller's IAM
    /// principal, organization, session, source VPC and IAM Roles Anywhere X.509 fields as claims.
    /// </summary>
    public abstract class VPCLatticeFunction : AbstractAspNetCoreFunction<VPCLatticeRequest, VPCLatticeResponse>
    {
        /// <inheritdoc/>
        protected VPCLatticeFunction()
            : base()
        {
        }

        /// <inheritdoc/>
        /// <param name="startupMode">Configure when the ASP.NET Core framework will be initialized</param>
        protected VPCLatticeFunction(StartupMode startupMode)
            : base(startupMode)
        {
        }

        /// <summary>
        /// Constructor used by Amazon.Lambda.AspNetCoreServer.Hosting to support ASP.NET Core
        /// projects using the Minimal API style.
        /// </summary>
        /// <param name="hostedServices"></param>
        protected VPCLatticeFunction(IServiceProvider hostedServices)
            : base(hostedServices)
        {
            _hostServices = hostedServices;
        }

        /// <inheritdoc/>
        protected override void MarshallRequest(InvokeFeatures features, VPCLatticeRequest lambdaRequest, ILambdaContext lambdaContext)
        {
            {
                var authFeatures = (IHttpAuthenticationFeature)features;

                var identity = lambdaRequest.RequestContext?.Identity;
                if (identity != null)
                {
                    var claims = new List<Claim>();
                    AddClaimIfNotEmpty(claims, ClaimTypes.NameIdentifier, identity.Principal);
                    AddClaimIfNotEmpty(claims, "principal", identity.Principal);
                    AddClaimIfNotEmpty(claims, "principalOrgID", identity.PrincipalOrgID);
                    AddClaimIfNotEmpty(claims, "sessionName", identity.SessionName);
                    AddClaimIfNotEmpty(claims, "sourceVpcArn", identity.SourceVpcArn);
                    AddClaimIfNotEmpty(claims, "x509IssuerOu", identity.X509IssuerOu);
                    AddClaimIfNotEmpty(claims, "x509SanDns", identity.X509SanDns);
                    AddClaimIfNotEmpty(claims, "x509SanNameCn", identity.X509SanNameCn);
                    AddClaimIfNotEmpty(claims, "x509SanUri", identity.X509SanUri);
                    AddClaimIfNotEmpty(claims, "x509SubjectCn", identity.X509SubjectCn);

                    // Only create an authenticated identity when VPC Lattice actually authenticated
                    // the caller. A request that only identifies the source VPC, for example when
                    // no auth policy is attached, must not look authenticated to ASP.NET Core.
                    if (!string.IsNullOrEmpty(identity.Principal) || !string.IsNullOrEmpty(identity.X509SubjectCn))
                    {
                        var claimsIdentity = new ClaimsIdentity(
                            claims,
                            string.IsNullOrEmpty(identity.Type) ? "VPCLattice" : identity.Type,
                            ClaimTypes.NameIdentifier,
                            ClaimTypes.Role);
                        authFeatures.User = new ClaimsPrincipal(claimsIdentity);
                        _logger.LogDebug($"Configuring HttpContext.User with {claims.Count} claims coming from VPC Lattice's request context identity");
                    }
                }

                // Call consumers customize method in case they want to change how the VPC Lattice
                // identity was marshalled into the ASP.NET Core authentication feature.
                PostMarshallHttpAuthenticationFeature(authFeatures, lambdaRequest, lambdaContext);
            }

            {
                var requestFeatures = (IHttpRequestFeature)features;

                // The V2 event does not carry the scheme. VPC Lattice forwards the client's
                // headers, so honor x-forwarded-proto when the caller sent one and otherwise
                // default to https, which is how VPC Lattice services are normally reached.
                requestFeatures.Scheme = GetSingleHeaderValue(lambdaRequest, "x-forwarded-proto") ?? "https";
                requestFeatures.Method = lambdaRequest.Method;

                // In the V2 event structure the path includes the query string when one is
                // present. Split it back apart so Path is the resource path, QueryString is the
                // query string and RawTarget is the untouched request target.
                var rawPath = lambdaRequest.Path ?? "/";
                string rawQueryString;
                var queryIndex = rawPath.IndexOf('?');
                if (queryIndex >= 0)
                {
                    rawQueryString = rawPath.Substring(queryIndex);
                    rawPath = rawPath.Substring(0, queryIndex);
                }
                else
                {
                    rawQueryString = Utilities.CreateQueryStringParameters(
                        null, lambdaRequest.QueryStringParameters, false);
                }

                if (rawPath.Length == 0)
                {
                    rawPath = "/";
                }

                requestFeatures.RawTarget = rawPath + rawQueryString;
                requestFeatures.QueryString = rawQueryString;
                requestFeatures.Path = Utilities.DecodeResourcePath(rawPath);

                Utilities.SetHeadersCollection(requestFeatures.Headers, null, lambdaRequest.Headers);

                if (!string.IsNullOrEmpty(lambdaRequest.Body))
                {
                    requestFeatures.Body = Utilities.ConvertLambdaRequestBodyToAspNetCoreBody(
                        lambdaRequest.Body, lambdaRequest.IsBase64Encoded);
                }

                // Make sure the content-length header is set if the header was not present.
                const string contentLengthHeaderName = "Content-Length";
                if (!requestFeatures.Headers.ContainsKey(contentLengthHeaderName))
                {
                    requestFeatures.Headers[contentLengthHeaderName] = requestFeatures.Body == null
                        ? "0"
                        : requestFeatures.Body.Length.ToString(CultureInfo.InvariantCulture);
                }

                // Call consumers customize method in case they want to change how the VPC Lattice
                // request was marshalled into the ASP.NET Core request.
                PostMarshallRequestFeature(requestFeatures, lambdaRequest, lambdaContext);
            }

            {
                // Set up connection features. VPC Lattice adds X-Forwarded-For to every request;
                // the first entry is the original client when proxies appended their own.
                var connectionFeatures = (IHttpConnectionFeature)features;

                var remoteIpAddressStr = GetSingleHeaderValue(lambdaRequest, "x-forwarded-for");
                if (!string.IsNullOrEmpty(remoteIpAddressStr))
                {
                    var firstAddress = remoteIpAddressStr.Split(',')[0].Trim();
                    if (IPAddress.TryParse(firstAddress, out var remoteIpAddress))
                    {
                        connectionFeatures.RemoteIpAddress = remoteIpAddress;
                    }
                }

                var remotePort = GetSingleHeaderValue(lambdaRequest, "x-forwarded-port");
                if (!string.IsNullOrEmpty(remotePort) &&
                    int.TryParse(remotePort, NumberStyles.Integer, CultureInfo.InvariantCulture, out var port))
                {
                    connectionFeatures.RemotePort = port;
                }

                // Call consumers customize method in case they want to change how the VPC Lattice
                // request was marshalled into the ASP.NET Core connection feature.
                PostMarshallConnectionFeature(connectionFeatures, lambdaRequest, lambdaContext);
            }
        }

        /// <inheritdoc/>
        protected override VPCLatticeResponse MarshallResponse(IHttpResponseFeature responseFeatures, ILambdaContext lambdaContext, int statusCodeIfNotSet = 200)
        {
            var response = new VPCLatticeResponse
            {
                StatusCode = responseFeatures.StatusCode != 0 ? responseFeatures.StatusCode : statusCodeIfNotSet,
                Headers = new Dictionary<string, string>()
            };

            string contentType = null;
            string contentEncoding = null;

            if (responseFeatures.Headers != null)
            {
                foreach (var kvp in responseFeatures.Headers)
                {
                    // The VPC Lattice response carries one string per header name. Combine
                    // repeated values the way HTTP list headers are combined instead of dropping
                    // all but the first value.
                    response.Headers[kvp.Key] = string.Join(", ", kvp.Value.ToArray());

                    if (kvp.Key.Equals("Content-Type", StringComparison.OrdinalIgnoreCase))
                    {
                        contentType = kvp.Value[0];
                    }
                    else if (kvp.Key.Equals("Content-Encoding", StringComparison.OrdinalIgnoreCase))
                    {
                        contentEncoding = kvp.Value[0];
                    }
                }
            }

// Disabled in case the user's ASP.NET Core application is still using the older API that set the body on the response feature instead of the new API that sets the body on the HttpResponse object.
#pragma warning disable CS0618
            if (responseFeatures.Body != null)
            {
                // Figure out how we should treat the response content, check encoding first to
                // see if the body is compressed, then check the content type.
                var rcEncoding = GetResponseContentEncodingForContentEncoding(contentEncoding);
                if (rcEncoding != ResponseContentEncoding.Base64)
                {
                    rcEncoding = GetResponseContentEncodingForContentType(contentType);
                }

                (response.Body, response.IsBase64Encoded) = Utilities.ConvertAspNetCoreBodyToLambdaBody(responseFeatures.Body, rcEncoding);
            }
#pragma warning restore CS0618

            PostMarshallResponseFeature(responseFeatures, response, lambdaContext);

            _logger.LogDebug($"Response Base 64 Encoded: {response.IsBase64Encoded}");

            return response;
        }

        private protected override void InternalCustomResponseExceptionHandling(VPCLatticeResponse lambdaResponse, ILambdaContext lambdaContext, Exception ex)
        {
            lambdaResponse.Headers ??= new Dictionary<string, string>();
            lambdaResponse.Headers["ErrorType"] = ex.GetType().Name;
        }

        /// <inheritdoc/>
        protected override HttpResponseStreamPrelude BuildStreamingPrelude(IHttpResponseFeature responseFeature) => throw new NotImplementedException();

        private static void AddClaimIfNotEmpty(List<Claim> claims, string claimType, string value)
        {
            if (!string.IsNullOrEmpty(value))
            {
                claims.Add(new Claim(claimType, value));
            }
        }

        private static string GetSingleHeaderValue(VPCLatticeRequest request, string headerName)
        {
            if (request.Headers == null)
            {
                return null;
            }

            var kvp = request.Headers.FirstOrDefault(
                x => string.Equals(x.Key, headerName, StringComparison.OrdinalIgnoreCase));
            if (kvp.Value == null || kvp.Value.Count == 0)
            {
                return null;
            }

            return kvp.Value[0];
        }
    }
}
