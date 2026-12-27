using System.Collections.Generic;
using System.Runtime.Serialization;

namespace Amazon.Lambda.VPCLatticeEvents
{
    /// <summary>
    /// For requests coming in from Amazon VPC Lattice using the V1 Lambda event structure.
    /// https://docs.aws.amazon.com/vpc-lattice/latest/ug/lambda-functions.html
    /// </summary>
    /// <remarks>
    /// The V1 event structure is selected on the VPC Lattice target group
    /// (<c>lambdaEventStructureVersion</c> set to <c>V1</c>). Header values that were sent more
    /// than once are combined into a single comma separated string, only the last value of a
    /// repeated query string parameter is kept, and no request context or caller identity is
    /// included. New functions should prefer the V2 structure and
    /// <see cref="VPCLatticeRequest"/>; this type exists so existing V1 target groups can be
    /// handled with a typed event instead of raw JSON.
    /// </remarks>
    [DataContract]
    public class VPCLatticeV1Request
    {
        /// <summary>
        /// The path of the request from the client, including the query string when one is
        /// present, for example <c>/orders?status=open</c>.
        /// </summary>
        [DataMember(Name = "raw_path")]
        [System.Text.Json.Serialization.JsonPropertyName("raw_path")]
        public string RawPath { get; set; }

        /// <summary>
        /// The HTTP method used, for example <c>GET</c> or <c>POST</c>.
        /// </summary>
        [DataMember(Name = "method")]
        [System.Text.Json.Serialization.JsonPropertyName("method")]
        public string Method { get; set; }

        /// <summary>
        /// The headers sent with the request. A header that was sent more than once is combined
        /// into a single comma separated value. VPC Lattice adds an <c>X-Forwarded-For</c>
        /// header to every request.
        /// </summary>
        [DataMember(Name = "headers")]
        [System.Text.Json.Serialization.JsonPropertyName("headers")]
        public IDictionary<string, string> Headers { get; set; }

        /// <summary>
        /// The query string parameters that were part of the request. When a parameter was sent
        /// more than once only the last value is present.
        /// </summary>
        [DataMember(Name = "query_string_parameters")]
        [System.Text.Json.Serialization.JsonPropertyName("query_string_parameters")]
        public IDictionary<string, string> QueryStringParameters { get; set; }

        /// <summary>
        /// The HTTP request body.
        /// </summary>
        [DataMember(Name = "body")]
        [System.Text.Json.Serialization.JsonPropertyName("body")]
        public string Body { get; set; }

        /// <summary>
        /// True if the body of the request is base 64 encoded.
        /// </summary>
        [DataMember(Name = "is_base64_encoded")]
        [System.Text.Json.Serialization.JsonPropertyName("is_base64_encoded")]
        public bool IsBase64Encoded { get; set; }
    }
}
