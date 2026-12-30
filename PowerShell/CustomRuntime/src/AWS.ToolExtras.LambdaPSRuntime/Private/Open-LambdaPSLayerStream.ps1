function Open-LambdaPSLayerStream {
    <#
    .SYNOPSIS
        Opens a download stream for an image layer or config blob from its presigned ECR URL.
    .PARAMETER Url
        The URL Get-ECRDownloadUrlForLayer returned.
    .OUTPUTS
        System.IO.Stream
    .EXAMPLE
        $stream = Open-LambdaPSLayerStream -Url $layer.DownloadUrl

        Opens the layer for reading; dispose of the stream when done.
    #>
    [CmdletBinding()]
    [OutputType([System.IO.Stream])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrWhiteSpace()]
        [string]$Url
    )

    if ($null -eq $script:LambdaPSLayerHttpClient) { $script:LambdaPSLayerHttpClient = [System.Net.Http.HttpClient]::new() }
    $response = $script:LambdaPSLayerHttpClient.GetAsync($Url, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
    $null = $response.EnsureSuccessStatusCode()
    $response.Content.ReadAsStream()
}
