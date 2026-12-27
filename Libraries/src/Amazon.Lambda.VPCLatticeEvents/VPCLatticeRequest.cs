using System.Collections.Generic;
using System.Runtime.Serialization;

namespace Amazon.Lambda.VPCLatticeEvents
{
    /// <summary>
    /// For requests coming in from Amazon VPC Lattice using the V2 Lambda event structure.
    /// https://docs.aws.amazon.com/vpc-lattice/latest/ug/lambda-functions.html
    /// </summary>
    /// <remarks>
    /// The V2 event structure is selected on the VPC Lattice target group
    /// (<c>lambdaEventStructureVersion</c> set to <c>V2</c>). Unlike the V1 structure, header and
    /// query string values are always lists, so multi-value headers and query string parameters
    /// are preserved, and the event carries a request context identifying the service network,
    /// service, target group and authenticated caller.
    /// </remarks>
    [DataContract]
    public class VPCLatticeRequest
    {
        /// <summary>
        /// The version of the event structure. For this type the value is <c>2.0</c>.
        /// </summary>
        [DataMember(Name = "version")]
        [System.Text.Json.Serialization.JsonPropertyName("version")]
        public string Version { get; set; }

        /// <summary>
        /// The path of the request from the client, including the query string when one is present,
        /// for example <c>/orders?status=open</c>.
        /// </summary>
        [DataMember(Name = "path")]
        [System.Text.Json.Serialization.JsonPropertyName("path")]
        public string Path { get; set; }

        /// <summary>
        /// The HTTP method used, for example <c>GET</c> or <c>POST</c>.
        /// </summary>
        [DataMember(Name = "method")]
        [System.Text.Json.Serialization.JsonPropertyName("method")]
        public string Method { get; set; }

        /// <summary>
        /// The headers sent with the request. Each header maps to the list of values sent for it,
        /// in the order they were received. VPC Lattice adds an <c>X-Forwarded-For</c> header to
        /// every request.
        /// </summary>
        [DataMember(Name = "headers")]
        [System.Text.Json.Serialization.JsonPropertyName("headers")]
        public IDictionary<string, IList<string>> Headers { get; set; }

        /// <summary>
        /// The query string parameters that were part of the request. Each parameter maps to the
        /// list of values sent for it, in the order they were received.
        /// </summary>
        [DataMember(Name = "queryStringParameters")]
        [System.Text.Json.Serialization.JsonPropertyName("queryStringParameters")]
        public IDictionary<string, IList<string>> QueryStringParameters { get; set; }

        /// <summary>
        /// The HTTP request body.
        /// </summary>
        [DataMember(Name = "body")]
        [System.Text.Json.Serialization.JsonPropertyName("body")]
        public string Body { get; set; }

        /// <summary>
        /// True if the body of the request is base 64 encoded.
        /// </summary>
        [DataMember(Name = "isBase64Encoded")]
        [System.Text.Json.Serialization.JsonPropertyName("isBase64Encoded")]
        public bool IsBase64Encoded { get; set; }

        /// <summary>
        /// Information about the VPC Lattice service network, service and target group that
        /// delivered the request, and about the authenticated caller.
        /// </summary>
        [DataMember(Name = "requestContext")]
        [System.Text.Json.Serialization.JsonPropertyName("requestContext")]
        public VPCLatticeRequestContext RequestContext { get; set; }

        /// <summary>
        /// Information about the VPC Lattice resources that invoked the Lambda function.
        /// </summary>
        [DataContract]
        public class VPCLatticeRequestContext
        {
            /// <summary>
            /// The ARN of the service network that delivers the request.
            /// </summary>
            [DataMember(Name = "serviceNetworkArn")]
            [System.Text.Json.Serialization.JsonPropertyName("serviceNetworkArn")]
            public string ServiceNetworkArn { get; set; }

            /// <summary>
            /// The ARN of the service that receives the request.
            /// </summary>
            [DataMember(Name = "serviceArn")]
            [System.Text.Json.Serialization.JsonPropertyName("serviceArn")]
            public string ServiceArn { get; set; }

            /// <summary>
            /// The ARN of the target group that receives the request.
            /// </summary>
            [DataMember(Name = "targetGroupArn")]
            [System.Text.Json.Serialization.JsonPropertyName("targetGroupArn")]
            public string TargetGroupArn { get; set; }

            /// <summary>
            /// The identity information for the caller. Fields are only present when the
            /// corresponding authentication succeeded or the source could be identified.
            /// </summary>
            [DataMember(Name = "identity")]
            [System.Text.Json.Serialization.JsonPropertyName("identity")]
            public VPCLatticeIdentity Identity { get; set; }

            /// <summary>
            /// The AWS Region the request was received in.
            /// </summary>
            [DataMember(Name = "region")]
            [System.Text.Json.Serialization.JsonPropertyName("region")]
            public string Region { get; set; }

            /// <summary>
            /// The time the request was received, in microseconds since the epoch, as a string.
            /// </summary>
            [DataMember(Name = "timeEpoch")]
            [System.Text.Json.Serialization.JsonPropertyName("timeEpoch")]
            public string TimeEpoch { get; set; }
        }

        /// <summary>
        /// Identity information for the caller of a VPC Lattice request.
        /// </summary>
        [DataContract]
        public class VPCLatticeIdentity
        {
            /// <summary>
            /// The ARN of the VPC where the request originated. Present only if the source VPC
            /// can be identified.
            /// </summary>
            [DataMember(Name = "sourceVpcArn")]
            [System.Text.Json.Serialization.JsonPropertyName("sourceVpcArn")]
            public string SourceVpcArn { get; set; }

            /// <summary>
            /// The type of authentication that was used. The value is <c>AWS_IAM</c> if an auth
            /// policy is used and AWS authentication is successful.
            /// </summary>
            [DataMember(Name = "type")]
            [System.Text.Json.Serialization.JsonPropertyName("type")]
            public string Type { get; set; }

            /// <summary>
            /// The authenticated principal. Present only if AWS authentication is successful.
            /// </summary>
            [DataMember(Name = "principal")]
            [System.Text.Json.Serialization.JsonPropertyName("principal")]
            public string Principal { get; set; }

            /// <summary>
            /// The ID of the organization for the authenticated principal. Present only if AWS
            /// authentication is successful.
            /// </summary>
            [DataMember(Name = "principalOrgID")]
            [System.Text.Json.Serialization.JsonPropertyName("principalOrgID")]
            public string PrincipalOrgID { get; set; }

            /// <summary>
            /// The name of the authenticated session. Present only if AWS authentication is
            /// successful.
            /// </summary>
            [DataMember(Name = "sessionName")]
            [System.Text.Json.Serialization.JsonPropertyName("sessionName")]
            public string SessionName { get; set; }

            /// <summary>
            /// The issuer organizational unit (OU) from the client certificate. Present only when
            /// IAM Roles Anywhere credentials are used and authentication is successful.
            /// </summary>
            [DataMember(Name = "x509IssuerOu")]
            [System.Text.Json.Serialization.JsonPropertyName("x509IssuerOu")]
            public string X509IssuerOu { get; set; }

            /// <summary>
            /// The subject alternative name (DNS) from the client certificate. Present only when
            /// IAM Roles Anywhere credentials are used and authentication is successful.
            /// </summary>
            [DataMember(Name = "x509SanDns")]
            [System.Text.Json.Serialization.JsonPropertyName("x509SanDns")]
            public string X509SanDns { get; set; }

            /// <summary>
            /// The issuer alternative name (Name/CN) from the client certificate. Present only
            /// when IAM Roles Anywhere credentials are used and authentication is successful.
            /// </summary>
            [DataMember(Name = "x509SanNameCn")]
            [System.Text.Json.Serialization.JsonPropertyName("x509SanNameCn")]
            public string X509SanNameCn { get; set; }

            /// <summary>
            /// The subject alternative name (URI) from the client certificate. Present only when
            /// IAM Roles Anywhere credentials are used and authentication is successful.
            /// </summary>
            [DataMember(Name = "x509SanUri")]
            [System.Text.Json.Serialization.JsonPropertyName("x509SanUri")]
            public string X509SanUri { get; set; }

            /// <summary>
            /// The subject name (CN) from the client certificate. Present only when IAM Roles
            /// Anywhere credentials are used and authentication is successful.
            /// </summary>
            [DataMember(Name = "x509SubjectCn")]
            [System.Text.Json.Serialization.JsonPropertyName("x509SubjectCn")]
            public string X509SubjectCn { get; set; }
        }
    }
}
