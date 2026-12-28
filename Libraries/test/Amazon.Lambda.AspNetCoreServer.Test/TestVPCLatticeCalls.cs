using System.IO;
using System.Reflection;
using System.Threading.Tasks;

using Amazon.Lambda.TestUtilities;
using Amazon.Lambda.VPCLatticeEvents;

using Newtonsoft.Json;
using TestWebApp;

using Xunit;

namespace Amazon.Lambda.AspNetCoreServer.Test
{
    public class TestVPCLatticeCalls
    {
        [Fact]
        public async Task TestGetAllValues()
        {
            var context = new TestLambdaContext();

            var response = await InvokeVPCLatticeRequest(context, "values-get-all-vpclattice-request.json");

            Assert.Equal(200, response.StatusCode);
            Assert.Equal("[\"value1\",\"value2\"]", response.Body);
            Assert.True(response.Headers.ContainsKey("Content-Type"));
            Assert.Equal("application/json; charset=utf-8", response.Headers["Content-Type"]);
            Assert.False(response.IsBase64Encoded);
        }

        [Fact]
        public async Task TestGetMultiValueQueryString()
        {
            // The V2 event carries the query string both in the path and as multi-value
            // queryStringParameters; both values of mv-test must reach the application.
            var response = await InvokeVPCLatticeRequest("values-get-querystring-vpclattice-request.json");

            Assert.Equal(200, response.StatusCode);
            Assert.Equal("value1,value2", response.Body);
        }

        [Fact]
        public async Task TestPutWithBody()
        {
            var response = await InvokeVPCLatticeRequest("values-put-withbody-vpclattice-request.json");

            Assert.Equal(200, response.StatusCode);
            Assert.Equal("Agent, Smith", response.Body);
            Assert.True(response.Headers.ContainsKey("Content-Type"));
            Assert.Equal("text/plain; charset=utf-8", response.Headers["Content-Type"]);
        }

        [Fact]
        public async Task TestAuthenticatedCallerIdentity()
        {
            // The fixture identity has a principal, principalOrgID, sessionName and
            // sourceVpcArn. Together with the name identifier claim that is 5 claims, and the
            // bare [Authorize] endpoint must accept the request.
            var response = await InvokeVPCLatticeRequest("authtest-vpclattice-request.json");

            Assert.Equal(200, response.StatusCode);
            Assert.Equal("Claims=5", response.Body);
        }

        [Fact]
        public async Task TestSourceVpcOnlyIsNotAuthenticated()
        {
            // Without an authenticated principal the identity only identifies the source VPC,
            // so the bare [Authorize] endpoint must not treat the caller as authenticated.
            var response = await InvokeVPCLatticeRequest("authtest-vpclattice-no-principal-request.json");

            Assert.NotEqual(200, response.StatusCode);
        }

        private async Task<VPCLatticeResponse> InvokeVPCLatticeRequest(string fileName)
        {
            return await InvokeVPCLatticeRequest(new TestLambdaContext(), fileName);
        }

        private async Task<VPCLatticeResponse> InvokeVPCLatticeRequest(TestLambdaContext context, string fileName)
        {
            var lambdaFunction = new VPCLatticeLambdaFunction();
            var filePath = Path.Combine(Path.GetDirectoryName(GetType().GetTypeInfo().Assembly.Location), fileName);
            var requestStr = File.ReadAllText(filePath);
            var request = JsonConvert.DeserializeObject<VPCLatticeRequest>(requestStr);
            return await lambdaFunction.FunctionHandlerAsync(request, context);
        }
    }
}
