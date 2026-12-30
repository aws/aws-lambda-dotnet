function Build-LambdaPSRuntimeImage {
    <#
    .SYNOPSIS
        Builds a runtime-image or container-function project into a Docker Schema 2 image, under a manifest list for both architectures.
    .DESCRIPTION
        Wraps 'docker buildx build' so callers never have to remember the fragile flags that
        produce one Docker v2 Schema 2 image per architecture. It builds a project with a Dockerfile (a
        runtime image from New-LambdaPSRuntimeProject, or a container-image function from
        New-LambdaPSFunctionProject -Target Container) with provenance and SBOM attestations disabled
        and OCI media types turned off, and either loads the image locally or pushes it.

        A Container project's Dockerfile copies the project folder into the image with its hidden files
        (COPY . /var/task, less what .dockerignore lists), so keep secrets such as .env files out of it.

        The image ships the modules in the project's modules/ folder; it does not stage a handler's
        '#Requires -Modules'. Put the modules a container function needs in modules/, with
        Save-LambdaPSModule or New-LambdaPSFunctionProject -IncludeModule.

        The exact recipe issued is:

            docker buildx build [--builder <name>] --provenance=false --sbom=false [--pull] [--build-arg PWSH_SOURCE=rpm]
                --platform <linux/amd64|linux/arm64|linux/amd64,linux/arm64>
                --load -t <Tag> <Path>                                                 (local)
                --output type=image,oci-mediatypes=false,push=true --metadata-file <temp>
                -t <ImageUri> <Path>                                                   (-ImageUri)

        With -Tag, the image is loaded into the local docker image store under that tag. With
        -ImageUri, it is pushed: tagged ONLY with -ImageUri (a bare local tag would make buildx also
        try to push it to docker.io), and the result reports the pushed manifest's ImageDigest (read
        from buildx's --metadata-file), so the image can be referred to as
        <registry>/<repository>@<digest>. With docker's default builder (the docker driver), the pushed
        image is also stored in the local docker image store under -ImageUri; with a docker-container
        builder, the reserved-path check below pulls it there. Remove it with
        'docker image rm <ImageUri>' when it is not needed. A single x86_64 image installs Microsoft's signed
        RPM (PWSH_SOURCE=rpm); any other installs the pinned tarball.

        For both architectures, -ImageUri is a Docker manifest list; the scaffolded Dockerfile needs no
        emulator. The builder is, in order: -DockerBuilder, BUILDX_BUILDER, the 'docker buildx use' one,
        docker's own when it can build both (the containerd image store, as on Docker Desktop and Docker
        29). With none, the build fails with DockerBuilderNotAvailable. An edited Dockerfile whose final
        stage runs a step needs a builder that emulates the other platform.

        After the build, a runtime image (lambdaps-runtime.json Target CMR) is checked for files in
        /opt, /var/task and /tmp, which Lambda hides at run time. A local image is listed with 'docker run
        --rm --network none --user 0 --entrypoint /bin/sh', with a warning when that can't run (for example
        no /bin/sh, ls, wc, head or tr). A pushed image is checked only when its Dockerfile was edited: from
        ECR its layers are read (ecr:BatchGetImage, ecr:GetDownloadUrlForLayer), also warning about
        executables for the other architecture; from another registry it is pulled and listed.

        Apart from that check, a Docker build shells out to the docker CLI only and makes no AWS call. It does not create the
        ECR repository, set its policy or log docker in to it: New-LambdaPSRuntimeDeployment does
        all three, or use New-ECRRepository, Set-ECRRepositoryPolicy and Get-ECRLoginCommand.

        -BuildMethod NoDocker (or Auto, when docker or buildx is missing, and for both architectures of an unedited Dockerfile) builds and pushes the image
        without Docker, with the AWS.OCI.Builder library that ships in the module. It builds the recipe
        of the Dockerfile the module scaffolds (see Get-LambdaPSOciImagePlan), so it refuses a project
        whose Dockerfile was edited, and it can only push (-ImageUri). It reads an ECR authorization
        token with Get-ECRAuthorizationToken, honouring -Region, -ProfileName, -ProfileLocation and
        -Credential, instead of using docker login. It adds Microsoft's ICU libraries next to pwsh, so
        cultures work as in the Docker image. For both architectures it pushes each
        image under -ImageUri's tag plus -x86_64 or -arm64, reads each back with Get-ECRImageBatch, then
        puts a Docker manifest list of the two under the tag itself with Write-ECRImage.

        Errors it can raise, by error ID: LocalBuildSingleArchitecture, ContainerSingleArchitecture,
        ProjectNotFound, DockerfileNotFound, DriveNotFound, PathNotFileSystem, PwshArm64HashNotPinned,
        PwshX64HashNotPinned (a Docker arm64 build of a pwsh release with no pinned x64 hash),
        DockerBuilderNotAvailable, DockerNotFound, DockerBuildxNotFound and
        DockerDaemonNotRunning (the preflight, Test-LambdaPSContainerRuntime), ExternalToolFailed (docker exited with a non-zero code),
        and ReservedPathNotEmpty (the built runtime image has files in /opt, /var/task or /tmp); for
        a no-Docker build NoDockerLocalBuild, DockerfileModified, PwshX64HashNotPinned (an x86_64 build of a
        pwsh release with no pinned x64 hash), IcuPackageHashMismatch, OciBuilderNotFound, OciBuilderConflict,
        ImageUriNotTagged (an -ImageUri without a tag, for both architectures) and OciImagePushFailed.
    .PARAMETER Path
        The project directory containing the Dockerfile. Alias: -ProjectPath.
    .PARAMETER Tag
        The local image tag (for example 'powershell-runtime:v1') to load the image into the local
        docker image store under. Use -Tag or -ImageUri.
    .PARAMETER Architecture
        The target architecture: x86_64 (default, linux/amd64), arm64 (linux/arm64), or both for a runtime
        image's -ImageUri, which pushes one image that serves both. arm64 needs pinned SHA256s for the pwsh
        arm64 and x64 tarballs in the Dockerfile; a project scaffolded for a pwsh version without them is
        refused with PwshArm64HashNotPinned before docker runs, and one with only the x64 hash missing with
        PwshX64HashNotPinned before a Docker build.
    .PARAMETER ImageUri
        The fully-qualified image reference to push the image to (for example an ECR URI). Use
        -ImageUri or -Tag.
    .PARAMETER BuildMethod
        Auto (default): Docker when docker and buildx are installed and the daemon answers, else the
        no-Docker builder (-ImageUri only). It also uses the no-Docker builder when docker's buildx builder
        lists no -Architecture platform, for example with no emulator registered, and says so on the
        Information stream (tag LambdaPSBuild) unless -InformationAction is given. Auto also uses it for both
        architectures, unless the Dockerfile was edited. Docker: always docker buildx. NoDocker: always the no-Docker builder.
    .PARAMETER DockerBuilder
        Docker builds only: the buildx builder to use (docker buildx build --builder), for example one that
        setup-buildx-action or 'docker buildx create' made. Auto ignores it whenever it picks the no-Docker
        builder (see -BuildMethod), so pass -BuildMethod Docker with it. Without it, a Docker build for
        both architectures picks one as the description says.
    .PARAMETER Region
        ECR calls (a no-Docker push, or the check of an edited Dockerfile's pushed image): the ECR region. Defaults to the
        region in -ImageUri's host.
    .PARAMETER ProfileName
        ECR calls only: the AWS credential profile to read the ECR token with.
    .PARAMETER ProfileLocation
        ECR calls only: the credential file that holds -ProfileName.
    .PARAMETER Credential
        ECR calls only: an Amazon.Runtime.AWSCredentials object to read the ECR token with.
    .PARAMETER Pull
        Passes --pull, so docker refreshes the base image from its registry rather than building from
        a copy it already has. Off by default, as with docker build. A no-Docker build always reads the
        base image from its registry, so it ignores -Pull.
    .OUTPUTS
        AWS.ToolExtras.LambdaPSRuntime.RuntimeImage

        Tag (a local build) or ImageUri (a push), ImageDigest (the pushed manifest's digest; empty for a
        local build, or when buildx reported none), Architecture (x86_64 for both), Architectures, and
        Pushed. Nothing under -WhatIf.
    .EXAMPLE
        Build-LambdaPSRuntimeImage -Path ./powershell-runtime -Tag powershell-runtime:v1

        Builds the project for x86_64 and loads the image into the local docker store.
    .EXAMPLE
        Build-LambdaPSRuntimeImage -Path ./rt -Architecture x86_64, arm64 -ImageUri 111122223333.dkr.ecr.us-east-1.amazonaws.com/rt:v1

        Builds an image for both architectures and pushes it to the given ECR URI.
    #>
    [CmdletBinding(SupportsShouldProcess, PositionalBinding = $false, DefaultParameterSetName = 'Local')]
    [OutputType('AWS.ToolExtras.LambdaPSRuntime.RuntimeImage')]
    # -Credential is an Amazon.Runtime.AWSCredentials, as on every AWS.Tools cmdlet, not a PSCredential.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUsePSCredentialType', '',
        Justification = 'AWS.Tools -Credential takes an AWSCredentials object, not a PSCredential.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', '',
        Justification = 'AWS.Tools -Credential takes an AWSCredentials object, not a password string.')]
    param(
        [Parameter(Mandatory, Position = 0)]
        [Alias('ProjectPath')]
        [ValidateNotNullOrWhiteSpace()]
        [string]$Path,

        [Parameter(Mandatory, ParameterSetName = 'Local')]
        [ValidateNotNullOrWhiteSpace()]
        [string]$Tag,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [ValidateSet('x86_64', 'arm64')]
        [string[]]$Architecture = 'x86_64',

        [Parameter(Mandatory, ParameterSetName = 'Push')]
        [ValidateNotNullOrWhiteSpace()]
        [string]$ImageUri,

        [Parameter()]
        [ValidateSet('Auto', 'Docker', 'NoDocker')]
        [string]$BuildMethod = 'Auto',

        [Parameter()]
        [ValidateNotNullOrWhiteSpace()]
        [string]$DockerBuilder,

        [Parameter(ParameterSetName = 'Push')]
        [ValidateNotNullOrWhiteSpace()]
        [string]$Region,

        [Parameter(ParameterSetName = 'Push')]
        [ValidateNotNullOrWhiteSpace()]
        [string]$ProfileName,

        [Parameter(ParameterSetName = 'Push')]
        [ValidateNotNullOrWhiteSpace()]
        [string]$ProfileLocation,

        [Parameter(ParameterSetName = 'Push')]
        [ValidateNotNull()]
        [object]$Credential,

        [switch]$Pull
    )

    try {
        $push = $PSCmdlet.ParameterSetName -eq 'Push'
        $Architecture = @('x86_64', 'arm64') | Where-Object { $Architecture -contains $_ }
        $platforms = @($Architecture | ForEach-Object { if ($_ -eq 'arm64') { 'linux/arm64' } else { 'linux/amd64' } })
        # A local docker image store holds one platform unless it is the containerd store.
        if (-not $push -and $Architecture.Count -gt 1) {
            $PSCmdlet.ThrowTerminatingError(
                [System.Management.Automation.ErrorRecord]::new(
                    [System.ArgumentException]::new('-Tag builds one architecture. Pass -Architecture x86_64 or arm64, or push both with -ImageUri.', 'Architecture'),
                    'LocalBuildSingleArchitecture', [System.Management.Automation.ErrorCategory]::InvalidArgument, $Tag))
        }

        if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
            $PSCmdlet.ThrowTerminatingError(
                [System.Management.Automation.ErrorRecord]::new(
                    [System.IO.DirectoryNotFoundException]::new("Project directory '$Path' was not found."),
                    'ProjectNotFound', [System.Management.Automation.ErrorCategory]::ObjectNotFound, $Path))
        }

        $root = Resolve-LambdaPSPath -Path $Path
        $dockerfilePath = [System.IO.Path]::Combine($root, 'Dockerfile')
        if (-not (Test-Path -LiteralPath $dockerfilePath -PathType Leaf)) {
            # A container-free project has no Dockerfile: name the cmdlet that builds it.
            $marker = try { Get-LambdaPSProjectMarker -Path $root } catch { $null }
            $functionManifest = if ($null -eq $marker) { try { Get-LambdaPSFunctionManifest -Path $root } catch { $null } }
            $advice = if ($marker -and @('Layer', 'SelfContainedZip') -contains $marker.Target) {
                " It is a $($marker.Target) project: build it with Build-LambdaPSRuntimePackage."
            }
            elseif ($null -ne $functionManifest) {
                ' It is a function project: package it with Compress-LambdaPSFunctionPackage.'
            }
            $PSCmdlet.ThrowTerminatingError(
                [System.Management.Automation.ErrorRecord]::new(
                    [System.IO.FileNotFoundException]::new("No Dockerfile found in '$Path'.$advice"),
                    'DockerfileNotFound', [System.Management.Automation.ErrorCategory]::ObjectNotFound, $dockerfilePath))
        }

        # A version with no pinned arm64 hash is scaffolded amd64-only, with the placeholder left in the
        # Dockerfile; building it for arm64 would only fail inside docker, after the base image pull.
        $dockerfileText = [System.IO.File]::ReadAllText($dockerfilePath)
        if ($Architecture -contains 'arm64' -and $dockerfileText.Contains('__PWSH_ARM64_SHA256__')) {
            $pwshVersion = if ($dockerfileText -match '(?m)^ARG PWSH_VERSION=(\S+)') { $Matches[1] } else { '<version>' }
            $PSCmdlet.ThrowTerminatingError(
                [System.Management.Automation.ErrorRecord]::new(
                    [System.InvalidOperationException]::new(
                        ("The Dockerfile in '$Path' has no SHA256 for the pwsh $pwshVersion arm64 tarball (__PWSH_ARM64_SHA256__ is " +
                         "still a placeholder, because this module pins no arm64 hash for pwsh $pwshVersion), so it builds linux/amd64 " +
                         'only. Build with -Architecture x86_64, scaffold a pwsh version that has a pinned arm64 hash, or replace the ' +
                         "placeholder, and any __PWSH_X64_SHA256__, with the SHA256s of the official powershell-$pwshVersion-linux-arm64.tar.gz " +
                         "and powershell-$pwshVersion-linux-x64.tar.gz.")),
                    'PwshArm64HashNotPinned', [System.Management.Automation.ErrorCategory]::InvalidArgument, $dockerfilePath))
        }

        $marker = try { Get-LambdaPSProjectMarker -Path $root } catch { $null }
        if ($marker -and $marker.Target -eq 'Container' -and $Architecture.Count -gt 1) {
            $PSCmdlet.ThrowTerminatingError(
                [System.Management.Automation.ErrorRecord]::new(
                    [System.ArgumentException]::new("'$Path' is a function image project, and Lambda doesn't run a function from an image for both architectures. Pass -Architecture x86_64 or arm64.", 'Architecture'),
                    'ContainerSingleArchitecture', [System.Management.Automation.ErrorCategory]::InvalidArgument, $Path))
        }

        # The same docker and buildx check as the deploy preflight (DockerNotFound / DockerBuildxNotFound).
        # The build runs the docker program it found, so a docker function or alias cannot stand in for it.
        # Auto falls back to the no-Docker builder only when that check fails and the image is pushed.
        $dockerfileModified = Test-LambdaPSDockerfileModified -Path $root
        $resolved = Resolve-LambdaPSBuildMethod -BuildMethod $BuildMethod -Architecture $Architecture -LocalBuild:(-not $push) -DockerfileModified:$dockerfileModified
        if ($resolved.Method -eq 'NoDocker') {
            # Every check that reads only local files runs before ShouldProcess, so -WhatIf fails the same way.
            $plans = @($Architecture | ForEach-Object { Get-LambdaPSOciImagePlan -Path $root -Architecture $_ })
            $tokenRegion = if ($Region) { $Region }
            elseif ($ImageUri -match '\A[0-9]{12}\.dkr\.ecr\.([a-z0-9-]+)\.') { $Matches[1] }
            else {
                $advice = if ($BuildMethod -eq 'Auto' -and $Architecture.Count -gt 1) {
                    ' Pass -BuildMethod Docker to push it with docker, using a docker-container builder or the containerd image store.'
                }
                elseif ($BuildMethod -eq 'Auto') { ' Pass -BuildMethod Docker to push it with docker.' }
                $PSCmdlet.ThrowTerminatingError(
                    [System.Management.Automation.ErrorRecord]::new(
                        [System.ArgumentException]::new("'$ImageUri' is not an Amazon ECR image URI. The no-Docker build pushes to Amazon ECR only.$advice", 'ImageUri'),
                        'NoDockerTargetNotEcr', [System.Management.Automation.ErrorCategory]::InvalidArgument, $ImageUri))
            }
            # Each architecture's image is pushed under the tag plus its architecture, so the URI needs a tag to extend.
            if ($plans.Count -gt 1 -and $ImageUri -notmatch '\A[^/]+/(?<repository>[^:@]+):(?<tag>[^:/@]+)\z') {
                $PSCmdlet.ThrowTerminatingError(
                    [System.Management.Automation.ErrorRecord]::new(
                        [System.ArgumentException]::new("'$ImageUri' has no tag to push both architectures under. Pass -ImageUri <repository URI>:<tag>.", 'ImageUri'),
                        'ImageUriNotTagged', [System.Management.Automation.ErrorCategory]::InvalidArgument, $ImageUri))
            }
            if ($plans.Count -gt 1) { $repository, $imageTag = $Matches.repository, $Matches.tag }
            if (-not $PSCmdlet.ShouldProcess($root, "Build and push image '$ImageUri' without Docker")) {
                return
            }
            if ($BuildMethod -eq 'Auto') {
                # Shown by default, since the image differs from a Docker build; an -InformationAction the caller gives still applies.
                $shownInformation = @{}
                if (-not $PSBoundParameters.ContainsKey('InformationAction')) { $shownInformation.InformationAction = 'Continue' }
                Write-Information 'Building without Docker (AWS.OCI.Builder); -Verbose says why.' -Tags 'LambdaPSBuild' @shownInformation
            }
            $credentialParameter = Get-LambdaPSCredentialParameter -BoundParameters $PSBoundParameters -SessionState $PSCmdlet.SessionState
            $token = Get-LambdaPSEcrAuthorizationToken -Region $tokenRegion -CredentialParameter $credentialParameter
            if ($plans.Count -eq 1) {
                $digest = Invoke-LambdaPSOciImageBuild -Plan $plans[0] -ImageUri $ImageUri -AuthorizationToken $token
            }
            else {
                # The library pushes one platform per image, and only by tag.
                $images = foreach ($plan in $plans) {
                    $architectureUri = "$($ImageUri -replace ':[^:/@]+\z', ''):$imageTag-$($plan.Architecture)"
                    @{ Digest = (Invoke-LambdaPSOciImageBuild -Plan $plan -ImageUri $architectureUri -AuthorizationToken $token); Architecture = $plan.Architecture }
                }
                # The list goes to the same account as the images, which may not be the caller's.
                $registryId = if ($ImageUri -match '\A([0-9]{12})\.dkr\.ecr\.') { $Matches[1] }
                $digest = Publish-LambdaPSEcrImageIndex -RepositoryName $repository -Tag $imageTag -Image $images -RegistryId $registryId -Region $tokenRegion -CredentialParameter $credentialParameter
            }
            return [PSCustomObject]@{
                PSTypeName    = 'AWS.ToolExtras.LambdaPSRuntime.RuntimeImage'
                Tag           = $null
                ImageUri      = $ImageUri
                ImageDigest   = $digest
                Architecture  = $Architecture[0]
                Architectures = [string[]]$Architecture
                Pushed        = $true
            }
        }
        $containerRuntime = $resolved.ContainerRuntime
        # A Docker build for arm64 installs the tarball, and its first stage may run on an x86_64 host.
        if ($Architecture -contains 'arm64' -and $dockerfileText.Contains('__PWSH_X64_SHA256__')) {
            $pwshVersion = if ($dockerfileText -match '(?m)^ARG PWSH_VERSION=(\d+\.\d+\.\d+)\s*$') { $Matches[1] } else { '0.0.0' }
            $PSCmdlet.ThrowTerminatingError((New-LambdaPSPwshX64HashNotPinnedError -PwshVersion $pwshVersion))
        }

        $dockerArgs = [System.Collections.Generic.List[string]]::new()
        $dockerArgs.Add('buildx')
        $dockerArgs.Add('build')
        $dockerArgs.Add('--provenance=false')
        # No SBOM attestation either, whatever the builder or environment defaults to: an attestation
        # wraps the image in an index with an attestation manifest, so the push would not be the single
        # Docker v2 Schema 2 manifest this recipe produces.
        $dockerArgs.Add('--sbom=false')
        if ($Pull) { $dockerArgs.Add('--pull') }
        # A single x86_64 image installs Microsoft's signed RPM; the Dockerfile's default, the tarball, serves the rest.
        if ($Architecture.Count -eq 1 -and $Architecture[0] -eq 'x86_64') {
            $dockerArgs.Add('--build-arg')
            $dockerArgs.Add('PWSH_SOURCE=rpm')
        }
        if ($push) {
            # Direct single-step push: type=image + oci-mediatypes=false pushes a Docker v2
            # Schema 2 manifest straight to the registry.
            $dockerArgs.Add('--output')
            $dockerArgs.Add('type=image,oci-mediatypes=false,push=true')
            # buildx records the pushed manifest's digest here, so the caller can refer to exactly the
            # image it pushed rather than a tag that can be moved.
            $metadataFile = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "lambdaps-buildx-$([System.IO.Path]::GetRandomFileName()).json")
            $dockerArgs.Add('--metadata-file')
            $dockerArgs.Add($metadataFile)
        }
        else {
            # Local build: --load (shorthand for --output type=docker) lands a Schema 2 image in
            # the local docker store. It is mutually exclusive with --output type=image.
            $dockerArgs.Add('--load')
        }
        $dockerArgs.Add('--platform')
        $dockerArgs.Add($platforms -join ',')
        if ($push) {
            # On --push, tag ONLY with the registry-qualified ImageUri. Adding the bare local -t
            # $Tag as well makes buildx try to push it to docker.io/library/<Tag> too, which fails
            # with "denied: requested access to the resource is denied".
            $dockerArgs.Add('-t')
            $dockerArgs.Add($ImageUri)
        }
        else {
            # Local --load build: tag with the local name.
            $dockerArgs.Add('-t')
            $dockerArgs.Add($Tag)
        }
        $dockerArgs.Add($root)

        $action = if ($push) { "Build and push image '$ImageUri'" } else { "Build image '$Tag'" }
        if (-not $PSCmdlet.ShouldProcess($root, $action)) {
            return
        }

        # A step in the final stage (an edit, or the 1.0 Dockerfile) needs an emulator to build both.
        $needsEmulation = $dockerfileModified -or ($marker -and (Test-LambdaPSLegacyProject -Marker $marker))
        $builderName = Resolve-LambdaPSDockerBuilder -Path $containerRuntime.Path -Platform $platforms -DockerBuilder $DockerBuilder -NeedsEmulation:$needsEmulation
        if ($builderName) { $dockerArgs.InsertRange(2, [string[]]@('--builder', $builderName)) }

        $digest = $null
        try {
            Invoke-LambdaPSExternalTool -Executable $containerRuntime.Path -ArgumentList $dockerArgs.ToArray()
            if ($push -and (Test-Path -LiteralPath $metadataFile -PathType Leaf)) {
                # The image is pushed by now, so metadata buildx wrote in another shape leaves the digest
                # unknown rather than failing the build.
                try { $digest = [string](Get-Content -LiteralPath $metadataFile -Raw | ConvertFrom-Json -ErrorAction Stop).'containerimage.digest' }
                catch { Write-Verbose "Could not read the pushed image's digest from buildx's metadata: $($_.Exception.Message)" }
                if ([string]::IsNullOrWhiteSpace($digest)) { $digest = $null }
            }
        }
        catch {
            # A cross-architecture build fails inside the first RUN step with 'exec format error' when the
            # host has no emulator registered, and docker's exit code alone does not say so. The hint is added
            # only when docker's output says so; when the output is not available, it is worded conditionally,
            # since a cross-architecture build can also fail for unrelated reasons (a failed package install, say).
            $hostPlatform = if ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq 'Arm64') { 'linux/arm64' } else { 'linux/amd64' }
            $platform = @($platforms | Where-Object { $_ -ne $hostPlatform }) -join ', '
            if ($_.FullyQualifiedErrorId -like 'ExternalToolFailed*' -and $platform) {
                $output = $_.Exception.Data['Output']
                $emulation = 'on Linux, register QEMU with binfmt_misc (for example: docker run --privileged --rm ' +
                    'tonistiigi/binfmt --install all); Docker Desktop includes emulation.'
                if ($push) { $emulation += ' Or build with -BuildMethod NoDocker, which needs no emulator.' }
                $hint = if ($null -eq $output) {
                    "The build targets $platform on a $hostPlatform host. If docker reported 'exec format error', no " +
                    "emulator is registered for ${platform}: $emulation Otherwise, see the docker output above for the failing step."
                }
                elseif (@($platforms).Count -gt 1 -and @($output) -match 'Multi-platform build is not supported') {
                    # The no-Docker builder can't build an edited Dockerfile.
                    $advice = if ($dockerfileModified) { '' } else { ', or build with -BuildMethod Auto or NoDocker, which needs no Docker' }
                    "docker's builder can't build both architectures. Pass -DockerBuilder with a buildx builder that can$advice."
                }
                elseif (@($output) -match 'exec format error') {
                    "The build targets $platform on a $hostPlatform host and docker reported 'exec format error', so no " +
                    "emulator is registered for ${platform}: $emulation"
                }
                if ($hint) {
                    throw [System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new("$($_.Exception.Message) $hint", $_.Exception),
                        'ExternalToolFailed', [System.Management.Automation.ErrorCategory]::OperationStopped, 'docker')
                }
            }
            throw
        }
        finally {
            if ($push) { Remove-Item -LiteralPath $metadataFile -Force -ErrorAction SilentlyContinue }
        }

        # RUN steps can't be judged from the Dockerfile's text, so list the built image instead. Only a
        # project marked as a runtime image is checked: a function image's code belongs in /var/task. A
        # pushed image from the scaffolded Dockerfile isn't, since that Dockerfile leaves the paths empty.
        $ecrPush = if ($push -and $ImageUri -match '\A(?<account>[0-9]{12})\.dkr\.ecr\.(?<region>[a-z0-9-]+)\.[^/]+/(?<repository>[^:@]+)') { $Matches }
        if ($marker -and $marker.Target -eq 'CMR' -and $push -and $dockerfileModified -and $ecrPush) {
            $credentialParameter = Get-LambdaPSCredentialParameter -BoundParameters $PSBoundParameters -SessionState $PSCmdlet.SessionState
            $imageId = if ($digest) { @{ ImageDigest = $digest } } else { @{ ImageTag = ($ImageUri -replace '\A[^@]*:', '') } }
            $scanRegion = if ($Region) { $Region } else { $ecrPush.region }
            $findings = try { Get-LambdaPSEcrImageFinding -RepositoryName $ecrPush.repository -ImageId $imageId -RegistryId $ecrPush.account -Region $scanRegion -CredentialParameter $credentialParameter }
            catch {
                Write-Warning ("Image '$ImageUri' is pushed, but its files weren't checked for /opt, /var/task, /tmp or executables for the other " +
                    "architecture, because its layers couldn't be read ($($_.Exception.Message)). The check needs ecr:BatchGetImage and ecr:GetDownloadUrlForLayer.")
                $null
            }
            if ($findings.ForeignExecutable.Count -gt 0) {
                Write-Warning ("Image '$ImageUri' has executables built for the other architecture, which fail only when Lambda runs " +
                    "them: $(@($findings.ForeignExecutable | Select-Object -First 5) -join '; '). Install the right architecture's build, or " +
                    'build with -Architecture x86_64 when a dependency is x86_64 only.')
            }
            if ($findings.ReservedPath.Count -gt 0) {
                $PSCmdlet.ThrowTerminatingError(
                    [System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new(
                            ("Image '$ImageUri' has files in $(@($findings.ReservedPath | Select-Object -First 5) -join '; '). Lambda mounts the " +
                             "function's code over /var/task and its layers over /opt, and starts each execution environment with an empty " +
                             "/tmp, so the runtime can't use them. Install the files elsewhere (for example under /var/runtime) or remove them " +
                             "in the Dockerfile. The image is already pushed to '$ImageUri': don't publish it as a runtime version.")),
                        'ReservedPathNotEmpty', [System.Management.Automation.ErrorCategory]::InvalidData, $ImageUri))
            }
        }
        elseif ($marker -and $marker.Target -eq 'CMR' -and -not ($push -and -not $dockerfileModified)) {
            $imageRef = if (-not $push) { $Tag } elseif ($digest) { "$ImageUri@$digest" } else { $ImageUri }
            $listScript = 'for t in ls wc head tr; do command -v "$t" >/dev/null || { echo "$t not found in the image"; exit 4; }; done; rc=0; for d in /opt /var/task /tmp; do n=$(ls -A "$d" 2>/dev/null | wc -l); ' +
                'if [ "$n" -gt 0 ]; then echo "LAMBDAPS_RESERVED $d ($n entries): $(ls -A "$d" | head -n 5 | tr "\n" " ")"; rc=3; fi; done; exit $rc'
            # As root, so an image's USER can't hide a folder it can't read. A push is checked from the
            # registry by the digest it returns, so neither a local copy nor a moved tag stands in for it.
            $pullPolicy = if ($push) { 'always' } else { 'never' }
            foreach ($platform in $platforms) {
                $listArgs = @('run', '--rm', '--pull', $pullPolicy, '--network', 'none', '--user', '0', '--platform', $platform, '--entrypoint', '/bin/sh', $imageRef, '-c', $listScript)
                try { Invoke-LambdaPSExternalTool -Executable $containerRuntime.Path -ArgumentList $listArgs }
                catch {
                    $found = @($_.Exception.Data['Output'] | Where-Object { $_ -like 'LAMBDAPS_RESERVED *' } | ForEach-Object { $_.Substring(18).Trim() })
                    if ($found.Count -eq 0) {
                        $reason = @($_.Exception.Data['Output'])[-1]
                        if (-not $reason) { $reason = $_.Exception.Message }
                        Write-Warning "Could not list /opt, /var/task and /tmp in image '$imageRef' to check that they are empty: $reason"
                    }
                    else {
                        $pushedNote = if ($push) { " The image is already pushed to '$ImageUri': don't publish it as a runtime version." } else { '' }
                        $PSCmdlet.ThrowTerminatingError(
                            [System.Management.Automation.ErrorRecord]::new(
                                [System.InvalidOperationException]::new(
                                    ("Image '$imageRef' has files in $($found -join '; '). Lambda mounts the function's code over /var/task " +
                                     'and its layers over /opt, and starts each execution environment with an empty /tmp, so the runtime ' +
                                     "can't use them. Install the files elsewhere (for example under /var/runtime) or remove them in the " +
                                     "Dockerfile.$pushedNote")),
                                'ReservedPathNotEmpty', [System.Management.Automation.ErrorCategory]::InvalidData, $imageRef))
                    }
                }
            }
        }

        [PSCustomObject]@{
            PSTypeName    = 'AWS.ToolExtras.LambdaPSRuntime.RuntimeImage'
            Tag           = if ($push) { $null } else { $Tag }
            ImageUri      = if ($push) { $ImageUri } else { $null }
            ImageDigest   = $digest
            Architecture  = $Architecture[0]
            Architectures = [string[]]$Architecture
            Pushed        = [bool]$push
        }
    }
    catch {
        # Rethrow from this cmdlet: a helper's terminating error otherwise ends only the
        # statement that called it, and this cmdlet would carry on to its next step.
        $PSCmdlet.ThrowTerminatingError($_)
    }
}
