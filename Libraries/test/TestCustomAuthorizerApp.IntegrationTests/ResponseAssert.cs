using System.Net;
using System.Net.Http;
using System.Threading.Tasks;
using Xunit.Sdk;

namespace TestCustomAuthorizerApp.IntegrationTests;

/// <summary>
/// Status code assertions that include API Gateway diagnostics in the failure message.
/// </summary>
public static class ResponseAssert
{
    /// <summary>
    /// Fails the test if the response status code is not <paramref name="expected"/>. The failure message
    /// includes the response body and the API Gateway error type and request ID headers. These show which
    /// layer rejected the request: for example, a 403 whose body reports an explicit deny came from the
    /// authorizer, while other 403 bodies come from API Gateway before the authorizer ran.
    /// </summary>
    public static async Task StatusCodeAsync(HttpStatusCode expected, HttpResponseMessage response)
    {
        if (response.StatusCode == expected)
        {
            return;
        }

        var body = await response.Content.ReadAsStringAsync();
        throw new XunitException(
            $"Expected status {(int)expected} ({expected}) but got {(int)response.StatusCode} ({response.StatusCode}) " +
            $"from {response.RequestMessage?.Method} {response.RequestMessage?.RequestUri}.\n" +
            $"x-amzn-ErrorType: {GetHeader(response, "x-amzn-ErrorType")}\n" +
            $"x-amzn-RequestId: {GetHeader(response, "x-amzn-RequestId")}\n" +
            $"x-amz-apigw-id: {GetHeader(response, "x-amz-apigw-id")}\n" +
            $"Body: {body}");
    }

    private static string GetHeader(HttpResponseMessage response, string name)
    {
        return response.Headers.TryGetValues(name, out var values) ? string.Join(", ", values) : "<none>";
    }
}
