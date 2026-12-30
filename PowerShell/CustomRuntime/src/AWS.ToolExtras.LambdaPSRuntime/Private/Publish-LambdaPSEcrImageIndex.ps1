function Publish-LambdaPSEcrImageIndex {
    <#
    .SYNOPSIS
        Pushes a Docker manifest list that joins single-architecture images already in an ECR repository.
    .DESCRIPTION
        AWS.OCI.Builder pushes one image per platform, so a no-Docker build for both architectures pushes each
        and then this joins them. Lambda reads a version's architectures from the list's platforms.
    .PARAMETER RepositoryName
        The ECR repository that holds the images.
    .PARAMETER Tag
        The tag to put the manifest list under.
    .PARAMETER Image
        One entry per image: Digest (sha256:...) and Architecture (x86_64 or arm64).
    .PARAMETER RegistryId
        The account that owns the repository; the caller's account when omitted.
    .PARAMETER Region
        The repository's region.
    .PARAMETER CredentialParameter
        AWS credential parameters (ProfileName, ProfileLocation, Credential) to splat onto every AWS.Tools call.
    .OUTPUTS
        System.String

        The manifest list's digest.
    .EXAMPLE
        Publish-LambdaPSEcrImageIndex -RepositoryName rt -Tag v1 -Image @{ Digest = $x; Architecture = 'x86_64' }, @{ Digest = $a; Architecture = 'arm64' } -Region us-east-1

        Tags a manifest list of the two images as rt:v1 and returns its digest.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrWhiteSpace()]
        [string]$RepositoryName,

        [Parameter(Mandatory)]
        [ValidateNotNullOrWhiteSpace()]
        [string]$Tag,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [hashtable[]]$Image,

        [Parameter()]
        [string]$RegistryId,

        [Parameter(Mandatory)]
        [ValidateNotNullOrWhiteSpace()]
        [string]$Region,

        [Parameter()]
        [ValidateNotNull()]
        [hashtable]$CredentialParameter = @{}
    )

    $listMediaType = 'application/vnd.docker.distribution.manifest.list.v2+json'
    $clientConfig = Get-LambdaPSClientConfig -Service ECR
    $registry = if ($RegistryId) { @{ RegistryId = $RegistryId } } else { @{} }
    $batch = @{
        RepositoryName    = $RepositoryName
        AcceptedMediaType = 'application/vnd.docker.distribution.manifest.v2+json', 'application/vnd.oci.image.manifest.v1+json'
        Region            = $Region
        ClientConfig      = $clientConfig
    }
    $manifests = foreach ($entry in $Image) {
        $found = Get-ECRImageBatch @batch @registry -ImageId @{ ImageDigest = $entry.Digest } @CredentialParameter -ErrorAction Stop
        $pushed = @($found.Images)[0]
        if ($null -eq $pushed) {
            $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new(
                [System.InvalidOperationException]::new("ECR repository '$RepositoryName' has no image $($entry.Digest) to add to the manifest list '$Tag'."),
                'OciImagePushFailed', [System.Management.Automation.ErrorCategory]::ObjectNotFound, $entry.Digest))
        }
        [ordered]@{
            mediaType = [string]$pushed.ImageManifestMediaType
            size      = [System.Text.Encoding]::UTF8.GetByteCount([string]$pushed.ImageManifest)
            digest    = $entry.Digest
            platform  = [ordered]@{ architecture = $(if ($entry.Architecture -eq 'arm64') { 'arm64' } else { 'amd64' }); os = 'linux' }
        }
    }
    $list = [ordered]@{ schemaVersion = 2; mediaType = $listMediaType; manifests = @($manifests) } | ConvertTo-Json -Depth 5 -Compress
    $put = Write-ECRImage -RepositoryName $RepositoryName -ImageManifest $list -ImageManifestMediaType $listMediaType -ImageTag $Tag @registry -Region $Region -ClientConfig $clientConfig @CredentialParameter -Force -ErrorAction Stop
    [string]$put.ImageId.ImageDigest
}
