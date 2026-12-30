function Get-LambdaPSEcrImageFinding {
    <#
    .SYNOPSIS
        Reads a pushed image's layers from ECR and lists files in Lambda's reserved paths and executables built for the other architecture.
    .DESCRIPTION
        For each platform of the image (a manifest list, or one manifest), downloads its layers with
        Get-ECRDownloadUrlForLayer, applies their whiteouts, and reports what is left under /opt, /var/task and
        /tmp, which Lambda hides at run time. It also reads the ELF header of each file left, and reports x86-64
        files in an arm64 image and aarch64 files in an x86_64 one, which fail only when Lambda runs them. Nothing is
        run, so it works for every platform on any host.
    .PARAMETER RepositoryName
        The ECR repository that holds the image.
    .PARAMETER ImageId
        The image to read: @{ ImageDigest = ... } or @{ ImageTag = ... }.
    .PARAMETER RegistryId
        The account that owns the repository, when it isn't the caller's.
    .PARAMETER Region
        The repository's region.
    .PARAMETER CredentialParameter
        AWS credential parameters (ProfileName, ProfileLocation, Credential) to splat onto every AWS.Tools call.
    .OUTPUTS
        System.Management.Automation.PSCustomObject

        ReservedPath and ForeignExecutable: one string per finding, each naming its platform.
    .EXAMPLE
        Get-LambdaPSEcrImageFinding -RepositoryName rt -ImageId @{ ImageTag = 'v1' } -Region us-east-1

        Returns ReservedPath 'linux/arm64: /opt/leftover.md' for an image that left a file in /opt.
    #>
    [CmdletBinding()]
    [OutputType([System.Management.Automation.PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrWhiteSpace()]
        [string]$RepositoryName,

        [Parameter(Mandatory)]
        [hashtable]$ImageId,

        [Parameter()]
        [string]$RegistryId,

        [Parameter(Mandatory)]
        [ValidateNotNullOrWhiteSpace()]
        [string]$Region,

        [Parameter()]
        [ValidateNotNull()]
        [hashtable]$CredentialParameter = @{}
    )

    $ecr = @{ RepositoryName = $RepositoryName; Region = $Region; ClientConfig = (Get-LambdaPSClientConfig -Service ECR) }
    if ($RegistryId) { $ecr.RegistryId = $RegistryId }
    $accept = 'application/vnd.docker.distribution.manifest.list.v2+json', 'application/vnd.docker.distribution.manifest.v2+json',
        'application/vnd.oci.image.index.v1+json', 'application/vnd.oci.image.manifest.v1+json'
    $readManifest = {
        param([hashtable]$Id)
        # ECR lists a missing image under Failures rather than throwing.
        $found = Get-ECRImageBatch @ecr -ImageId $Id -AcceptedMediaType $accept @CredentialParameter -ErrorAction Stop
        if (@($found.Images).Count -eq 0) {
            $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new(
                [System.InvalidOperationException]::new("ECR repository '$RepositoryName' has no image $($Id.Values -join '') to check."),
                'ImageNotFound', [System.Management.Automation.ErrorCategory]::ObjectNotFound, $RepositoryName))
        }
        $found.Images[0].ImageManifest | ConvertFrom-Json
    }
    $top = & $readManifest $ImageId
    $images = if ($top.PSObject.Properties.Name -contains 'manifests') {
        foreach ($entry in $top.manifests) { @{ Platform = "$($entry.platform.os)/$($entry.platform.architecture)"; Manifest = & $readManifest @{ ImageDigest = $entry.digest } } }
    }
    else {
        $config = Get-ECRDownloadUrlForLayer @ecr -LayerDigest $top.config.digest @CredentialParameter -ErrorAction Stop
        $configReader = [System.IO.StreamReader]::new((Open-LambdaPSLayerStream -Url $config.DownloadUrl))
        try { $configJson = $configReader.ReadToEnd() | ConvertFrom-Json }
        finally { $configReader.Dispose() }
        @{ Platform = "$($configJson.os)/$($configJson.architecture)"; Manifest = $top }
    }

    # e_machine: x86-64 and AArch64.
    $foreignMachine = @{ 'linux/amd64' = 0xB7; 'linux/arm64' = 0x3E }
    $reserved = [System.Collections.Generic.List[string]]::new()
    $foreign = [System.Collections.Generic.List[string]]::new()
    $header = [byte[]]::new(20)
    foreach ($image in $images) {
        $present = [System.Collections.Generic.Dictionary[string, bool]]::new([System.StringComparer]::Ordinal)
        $foreignAt = [System.Collections.Generic.Dictionary[string, bool]]::new([System.StringComparer]::Ordinal)
        foreach ($layer in $image.Manifest.layers) {
            $url = (Get-ECRDownloadUrlForLayer @ecr -LayerDigest $layer.digest @CredentialParameter -ErrorAction Stop).DownloadUrl
            $stream = Open-LambdaPSLayerStream -Url $url
            $reader = [System.Formats.Tar.TarReader]::new([System.IO.Compression.GZipStream]::new($stream, [System.IO.Compression.CompressionMode]::Decompress))
            try {
                while ($null -ne ($entry = $reader.GetNextEntry())) {
                    $entryPath = '/' + ($entry.Name -replace '\A(\./)+', '').TrimEnd('/')
                    $leaf = [System.IO.Path]::GetFileName($entryPath)
                    $folder = $entryPath.Substring(0, $entryPath.Length - $leaf.Length).TrimEnd('/')
                    # Whiteouts remove what a lower layer added, whole folders included.
                    if ($leaf.StartsWith('.wh.', [System.StringComparison]::Ordinal)) {
                        $gone = if ($leaf -ceq '.wh..wh..opq') { "$folder/" } else { "$folder/$($leaf.Substring(4))" }
                        foreach ($seen in $present, $foreignAt) {
                            foreach ($key in @($seen.Keys)) { if ($key -ceq $gone -or $key.StartsWith($gone.TrimEnd('/') + '/', [System.StringComparison]::Ordinal)) { $null = $seen.Remove($key) } }
                        }
                        continue
                    }
                    if ($entryPath -match '\A/(opt|var/task|tmp)/') { $present[$entryPath] = $true }
                    # A later layer's file at the same path replaces the earlier one.
                    $null = $foreignAt.Remove($entryPath)
                    if ($entry.EntryType -in 'RegularFile', 'V7RegularFile' -and $entry.Length -ge 20) {
                        $read = $entry.DataStream.ReadAtLeast($header, 20, $false)
                        if ($read -eq 20 -and $header[0] -eq 0x7F -and $header[1] -eq 0x45 -and $header[2] -eq 0x4C -and $header[3] -eq 0x46 -and
                            ($header[18] + 256 * $header[19]) -eq $foreignMachine[$image.Platform]) {
                            $foreignAt[$entryPath] = $true
                        }
                    }
                }
            }
            finally { $reader.Dispose() }
        }
        foreach ($entryPath in @($present.Keys | Sort-Object)) { $reserved.Add("$($image.Platform): $entryPath") }
        foreach ($entryPath in @($foreignAt.Keys | Sort-Object)) { $foreign.Add("$($image.Platform): $entryPath") }
    }
    [PSCustomObject]@{ ReservedPath = $reserved.ToArray(); ForeignExecutable = $foreign.ToArray() }
}
