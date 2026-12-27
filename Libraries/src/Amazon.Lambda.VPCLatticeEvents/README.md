# Amazon.Lambda.VPCLatticeEvents

This package contains classes that can be used as requests and responses for Lambda functions that are targets of an
[Amazon VPC Lattice](https://docs.aws.amazon.com/vpc-lattice/latest/ug/lambda-functions.html) target group.

# Classes

## VPCLatticeRequest

The [VPCLatticeRequest](./VPCLatticeRequest.cs) class contains information relating to a request coming from VPC Lattice
when the target group is configured with the **V2** Lambda event structure (`lambdaEventStructureVersion` set to `V2`).
Header and query string values are lists, so values sent more than once are preserved in order. The `RequestContext`
identifies the service network, service and target group that delivered the request, and its `Identity` carries the
authenticated caller (IAM principal, organization, session, source VPC, and IAM Roles Anywhere X.509 fields) when
authentication succeeded.

## VPCLatticeV1Request

The [VPCLatticeV1Request](./VPCLatticeV1Request.cs) class covers target groups still configured with the **V1** event
structure. Repeated headers are combined into one comma separated value, only the last value of a repeated query string
parameter is kept, and there is no request context. New functions should prefer V2.

## VPCLatticeResponse

The [VPCLatticeResponse](./VPCLatticeResponse.cs) class is the response shape for both event structure versions. It must
include the status code, headers and base64 encoding flag; the body can be omitted. Binary content must be base64
encoded with `IsBase64Encoded` set to `true`. VPC Lattice does not honor hop-by-hop headers and computes
`Content-Length` itself.

# Sample Functions

The following is a sample Lambda function that receives a VPC Lattice V2 request, writes some of the request data to
CloudWatch Logs, and responds with a 200 status and the same body as the request. (Note that by default anything written
to Console will be logged as CloudWatch Logs events.)

### Function handler

```csharp
using Amazon.Lambda.VPCLatticeEvents;

public class Function
{
    public VPCLatticeResponse Handler(VPCLatticeRequest request)
    {
        Console.WriteLine($"Processing {request.Method} {request.Path} from service {request.RequestContext?.ServiceArn}.");
        Console.WriteLine($"Caller principal = {request.RequestContext?.Identity?.Principal}.");
        Console.WriteLine($"Body size = {request.Body?.Length ?? 0}.");

        return new VPCLatticeResponse
        {
            Body = request.Body,
            StatusCode = 200,
            Headers = new Dictionary<string, string> { { "Content-Type", "application/json" } }
        };
    }
}
```

ASP.NET Core applications can instead derive from `VPCLatticeFunction` in the
[Amazon.Lambda.AspNetCoreServer](../Amazon.Lambda.AspNetCoreServer) package, or register
`LambdaEventSource.VPCLattice` with `AddAWSLambdaHosting` from Amazon.Lambda.AspNetCoreServer.Hosting when using the
Minimal API hosting model.
