function Resolve-LambdaPSDockerBuilder {
    <#
    .SYNOPSIS
        Picks the buildx builder for a Docker build.
    .DESCRIPTION
        In order: -DockerBuilder, BUILDX_BUILDER, then docker's current builder for one platform. For both:
        the current builder if 'docker buildx use' selected it (as setup-buildx-action does), or if it is
        docker's own builder on the containerd store and needs no emulator, or lists both platforms.

        Returns the name for --builder, or nothing for docker's current builder. Raises
        DockerBuilderNotAvailable when no builder can build both.
    .PARAMETER Path
        The docker executable, as Test-LambdaPSContainerRuntime found it.
    .PARAMETER Platform
        The platforms to build, for example linux/amd64 and linux/arm64.
    .PARAMETER DockerBuilder
        The builder the caller named, used as given.
    .PARAMETER NeedsEmulation
        The Dockerfile runs a step in its final stage, so a builder for both must emulate the other platform.
    .OUTPUTS
        System.String
    .EXAMPLE
        Resolve-LambdaPSDockerBuilder -Path /usr/bin/docker -Platform linux/amd64, linux/arm64

        Returns nothing on Docker Desktop, whose own builder builds both; raises DockerBuilderNotAvailable on a classic image store.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrWhiteSpace()]
        [string]$Path,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string[]]$Platform,

        [Parameter()]
        [string]$DockerBuilder,

        [switch]$NeedsEmulation
    )

    if ($DockerBuilder) { return $DockerBuilder }
    if ($env:BUILDX_BUILDER) { return $env:BUILDX_BUILDER }
    if ($Platform.Count -lt 2) { return }

    $PSNativeCommandUseErrorActionPreference = $false
    $inspect = @(& $Path buildx inspect 2>&1 | ForEach-Object { [string]$_ })
    $driverLine = if ($LASTEXITCODE -eq 0) { @($inspect -match '^Driver:')[0] }
    $driver = if ($driverLine -match '^Driver:\s*(\S+)') { $Matches[1] }
    if ($driver -and $driver -ne 'docker') { return }
    if ($driver -eq 'docker') {
        $imageStore = [string](& $Path info --format '{{json .DriverStatus}}' 2>$null)
        $listed = @(Get-LambdaPSDockerBuilderPlatform -Path $Path | ForEach-Object { ($_ -split '/')[0, 1] -join '/' })
        $emulates = @($Platform | Where-Object { $listed -notcontains $_ }).Count -eq 0
        if ($imageStore -match 'io\.containerd\.snapshotter' -and (-not $NeedsEmulation -or $emulates)) { return }
    }

    throw [System.Management.Automation.ErrorRecord]::new(
        [System.InvalidOperationException]::new(
            ("No docker builder here can build $($Platform -join ' and '): docker's own builder can't, and 'docker buildx use' " +
             'selected no other. Pass -DockerBuilder with a buildx builder that can (or set BUILDX_BUILDER), or pass -Architecture x86_64.')),
        'DockerBuilderNotAvailable', [System.Management.Automation.ErrorCategory]::ResourceUnavailable, $Platform)
}
