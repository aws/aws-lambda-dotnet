using System.Collections.Generic;
using System.Runtime.Serialization;

namespace Amazon.Lambda.VPCLatticeEvents
{
    /// <summary>
    /// For response objects for Lambda functions handling requests from Amazon VPC Lattice.
    /// The same response shape is used for both the V1 and V2 Lambda event structures.
    /// https://docs.aws.amazon.com/vpc-lattice/latest/ug/lambda-functions.html
    /// </summary>
    [DataContract]
    public class VPCLatticeResponse
    {
        /// <summary>
        /// The HTTP status code for the response.
        /// </summary>
        [DataMember(Name = "statusCode")]
        [System.Text.Json.Serialization.JsonPropertyName("statusCode")]
        public int StatusCode { get; set; }

        /// <summary>
        /// The HTTP headers returned in the response. VPC Lattice does not honor hop-by-hop
        /// headers such as <c>Connection</c> or <c>Transfer-Encoding</c>, and computes
        /// <c>Content-Length</c> itself, so those headers can be omitted.
        /// </summary>
        [DataMember(Name = "headers")]
        [System.Text.Json.Serialization.JsonPropertyName("headers")]
        public IDictionary<string, string> Headers { get; set; }

        /// <summary>
        /// The response body. This can be omitted when the response has no body.
        /// </summary>
        [DataMember(Name = "body")]
        [System.Text.Json.Serialization.JsonPropertyName("body")]
        public string Body { get; set; }

        /// <summary>
        /// Flag indicating whether the body should be treated as a base64-encoded string.
        /// Binary response content must be base64 encoded with this flag set to true so VPC
        /// Lattice decodes it before sending it to the client.
        /// </summary>
        [DataMember(Name = "isBase64Encoded")]
        [System.Text.Json.Serialization.JsonPropertyName("isBase64Encoded")]
        public bool IsBase64Encoded { get; set; }
    }
}
