function New-LambdaPSRuntimeDeployment {
    <#
    .SYNOPSIS
        Scaffolds and builds a PowerShell runtime image, pushes it to ECR, publishes it as a
        customer-managed runtime version, and points a runtime alias at it, in one command.
    .DESCRIPTION
        Runs the full deploy flow end to end: preflight the Docker build toolchain (docker + buildx,
        via Test-LambdaPSContainerRuntime) and the runtime (see below), scaffold a runtime-image
        project (via New-LambdaPSRuntimeProject, forwarding -IncludeModule so the scaffolder stages a
        version-pinned set of modules into it), build the image locally, ensure the ECR repository
        and a Lambda pull grant scoped to this runtime (aws:SourceAccount and aws:SourceArn), push the
        image (via Build-LambdaPSRuntimeImage), register the customer-managed runtime and publish the
        version by the pushed image's digest, wait for the version to reach ACTIVE, and point an
        alias at it. A version that does not reach ACTIVE is a terminating error, so the cmdlet never
        reports success over a runtime that cannot be invoked.

        Running the same command again, without -ProjectPath, patches the runtime: it installs the
        newest pwsh release the build can verify (see -PowerShellVersion) and prints which, publishes it as the next version (see -RuntimeVersion) with the
        release note 'pwsh <release>', and moves the alias. When the alias already pointed at a version,
        it returns that version as PreviousRuntimeVersion, which Update-LMCRuntimeAlias
        -RuntimeVersion takes to roll the patch back. After a patch that changes the pwsh release,
        a cold start can exceed Lambda's 10-second init limit while Lambda loads the new image. Init
        then re-runs in the invoke, and the request succeeds if the function's timeout and its caller's
        timeout allow.
        Because an unchanged command picks up new pwsh releases, a pipeline that runs it on every commit
        also patches the alias's functions. Deploy to a test alias first (-RuntimeAlias test), then point
        the production alias at the same version with Update-LMCRuntimeAlias (New-LMCRuntimeAlias the
        first time).

        Docker is the only supported container CLI: the build depends on buildx flags that have no
        equivalent in podman, finch, or nerdctl. The Layer and self-contained .zip targets are the
        container-free path (New-LambdaPSRuntimeProject -Target Layer, Build-LambdaPSRuntimePackage).
        Where Docker is missing, -BuildMethod Auto (the default) or NoDocker builds and pushes the image
        without it (see Build-LambdaPSRuntimeImage): there is then no local build and no docker login.

        The AWS calls are made with AWS.Tools cmdlets. Read-only: Get-STSCallerIdentity,
        Get-ECRImageMetadata, Get-ECRRepository, Get-ECRRepositoryPolicy, Get-ECRLoginCommand,
        Get-LMCRuntime, Get-LMCRuntimeVersion, Get-LMCRuntimeVersionList (without -RuntimeVersion) and
        Get-LMCRuntimeAlias, Get-LMCRuntimeAliasList and Get-ECRImageBatch. State-changing: New-ECRRepository (when the repository does not exist, with
        immutable tags; an existing repository's tag mutability is left as it is), Set-ECRRepositoryPolicy
        (for the pull grant), Write-ECRImage (for a no-Docker build of both architectures, to put the manifest
        list), New-LMCRuntime (when the runtime does not exist), New-LMCRuntimeVersion, and New-LMCRuntimeAlias or
        Update-LMCRuntimeAlias.

        -RepositoryName is optional and defaults to -RuntimeName. An ECR repository name is stricter
        than a runtime name: it refuses names where '.' touches another separator, '_' touches '-', or
        three or more '_' run together, for example 'my..runtime'. A runtime name that is not a valid
        ECR repository name fails with a request for an explicit -RepositoryName, rather than being
        silently altered.

        Module staging is delegated entirely to the scaffolder: this cmdlet forwards -IncludeModule to
        New-LambdaPSRuntimeProject, which stages the requested modules (with transitive dependencies),
        downloading any that are not installed locally unless -MissingModuleAction is Stop. Module
        versions are never resolved implicitly: every -IncludeModule spec must pin an exact
        RequiredVersion, so a deployment is reproducible.

        Before anything is created, a read-only runtime preflight looks the runtime up. Where
        customer-managed runtimes are not offered (or the caller lacks lambda:GetRuntime) the service
        refuses with AccessDeniedException, and the deploy stops with RuntimeServiceAccessDenied. If the
        runtime already has -RuntimeVersion, the deploy stops with RuntimeVersionExists: versions are
        immutable, and pushing first would move the <RuntimeVersion> tag off the image that version
        runs. (The version is published by digest, so it keeps running, but an ECR lifecycle rule
        that expires untagged images could then delete its image.) If the ECR repository already has
        an image tagged <RuntimeVersion> (left by a run that pushed but did not publish, or used by
        another runtime sharing -RepositoryName), the deploy stops with RuntimeImageTagExists, so no
        tag is pushed over; a repository that cannot be read stops it with RuntimeImageTagCheckFailed.
        A version that cannot be read for any reason other than not existing stops the deploy with
        RuntimeVersionCheckFailed, rather than being taken as new. For a new version it then reads
        -RuntimeAlias, and stops with AliasArchitectureDropped if the new version lacks one of the
        alias's architectures. A missing alias is created by the deploy, and one scheduled for
        deletion stops it with RuntimeAliasPendingDeletion; any other failed read of the alias or its
        version, such as a refused lambda:GetRuntimeAlias or lambda:GetRuntimeVersion, stops the deploy
        with RuntimeAliasCheckFailed. A Docker build of one architecture is built before the ECR
        repository is ensured, so a failed build leaves nothing in AWS; the push reuses the local
        build's cache. A Docker build of both builds and pushes in one step. The local build leaves an image tagged
        <RepositoryName>:<RuntimeVersion> in the local docker store, and with docker's default builder
        the push also stores it there under its ECR image URI.

        Each state-changing stage is guarded by ShouldProcess, so -WhatIf previews the plan (the
        project path, the composed ECR image URI, the version and the alias) without creating or
        changing anything, and -Confirm asks once per stage: the steps inside a confirmed stage do
        not ask again, and declining a stage skips the stages after it, which need its output. The
        read-only preflights run under -WhatIf too, so a deploy that would fail on them fails there
        as well.

        Progress lines (the Docker toolchain found, the target image URI, and each stage as it
        completes) are written to the Information stream with the tag LambdaPSDeploy, so they are
        shown only with -InformationAction Continue; -InformationVariable collects them. The pwsh release,
        and a no-Docker build that -BuildMethod Auto chose, are shown unless -InformationAction is given.

        Besides parameter validation, the deploy can stop with these errors, by stage:
          inputs and preflight  RuntimeVersionNameTooLong, RuntimeAliasNameTooLong,
                                InvalidRepositoryName, ProfileNotFound, RegionNotResolved,
                                PowerShellVersionNotSpecific, UnknownPwshVersion,
                                PwshVersionNotFound (an x86_64 -PowerShellVersion release the
                                package repository does not list),
                                DriveNotFound and PathNotFileSystem (for -ProjectPath),
                                TargetIsFile, TargetNotEmpty,
                                TargetNotReadable (a -ProjectPath that cannot be listed),
                                ProjectParameterConflict,
                                InvalidProjectMarker, DockerNotFound, DockerBuildxNotFound,
                                DockerDaemonNotRunning,
                                RuntimeServiceAccessDenied, RuntimeVersionListFailed (the
                                runtime's versions could not be listed to name a new one),
                                RuntimeVersionCheckFailed, RuntimeVersionExists, RuntimeImageTagExists,
                                RuntimeImageTagCheckFailed, RuntimeAliasCheckFailed,
                                RuntimeAliasPendingDeletion, AliasArchitectureDropped (the
                                alias supports an architecture -Architecture does not),
                                PwshArm64HashNotPinned
                                (an arm64 build of a pwsh version with no pinned arm64 hash),
                                PwshX64HashNotPinned (a no-Docker or both-architecture x86_64
                                build of a pwsh version with no pinned x64 hash), PwshReleaseOlderThanAlias (the pinned
                                release is older than the one the alias runs, on the same line
                                and architecture)
          scaffold and modules  TargetOwnedByAnotherUser, IdCommandNotFound, TemplateNotFound,
                                AWSPowerShellModuleNotSupported (AWSPowerShell or
                                AWSPowerShell.NetCore in -IncludeModule), ModuleNameInvalid (an
                                -IncludeModule name that is a wildcard or a path),
                                ModuleVersionRequired, ModuleVersionSpelling, ModuleVersionConflict,
                                DependencyNameMissing, DependencyNameIsPath, DependencyVersionUnpinned,
                                ModuleClosureNotSettled, ModuleNotFoundLocally,
                                ModuleRepositoryNotFound, ModuleDownloadFailed, ModuleFolderIncomplete
                                (a module version folder with no <Name>.psd1), ModuleGuidMismatch (the
                                module's name and version exist only with another GUID than the one
                                -IncludeModule names),
                                ModuleInstallerNotFound, AWSToolsInstallerImportFailed
          build and push        ExternalToolFailed, EcrDockerLoginFailed, ReservedPathNotEmpty,
                                DockerBuilderNotAvailable (no builder can
                                build both, and -Architecture or the alias asks for both)
          publish               RuntimeCreateFailed (the message names the pushed image),
                                RuntimeVersionExists (a concurrent deploy published the same
                                version name), RuntimeVersionNotActive, RuntimeVersionTimeout,
                                RuntimeVersionWaitFailed
                                (the new version's state could not be read),
                                RuntimeImageArchitectureMismatch
          alias                 RuntimeAliasUpdateFailed (the version is published, but the alias
                                could not be created or moved; the message names the command to
                                finish with)
        A call the service refuses at another point surfaces the AWS.Tools error.
    .PARAMETER RuntimeName
        The customer-managed runtime name to create or reuse: lowercase letters, digits, '_', '.' and
        '-', starting and ending with a letter or digit, and at most 63 characters minus the length of
        the version name.
    .PARAMETER PowerShellVersion
        The PowerShell release the runtime image installs. 7.6.9 installs that exact release (the
        preflight line names a newer 7.6 release when Microsoft's RPM repository has one): give it
        to keep a runtime on one release, or to put x86_64 and arm64 runtimes on the same release. 7.6.*
        installs the newest 7.6 release the build can verify, and 7.* that of the highest 7.x line
        the module supports, so a later module release can move a 7.* runtime to a new line: patch
        with 7.6.*. A bare 7.6 is PowerShellVersionNotSpecific. For a Docker x86_64 build the
        newest release is the newest in Microsoft's RPM repository (the module's pinned release if the
        repository cannot be read), for arm64 or a no-Docker build the newest with a pinned tarball SHA256,
        and for both architectures the newest pinned for both.
        If that pinned release is older than the one the alias runs, on the same line and
        architecture, the deploy stops with PwshReleaseOlderThanAlias.
    .PARAMETER IncludeModule
        Modules to bake into the runtime, forwarded to New-LambdaPSRuntimeProject (with transitive
        dependencies). Accepts a list. Each specification must pin an exact RequiredVersion (for
        example @{ ModuleName = 'AWS.Tools.S3'; RequiredVersion = '5.0.274' }); minimum-version and
        version-range specs are rejected. Versions are never resolved implicitly. AWSPowerShell (the
        Windows PowerShell module, which doesn't run in PowerShell 7) and AWSPowerShell.NetCore (every
        AWS service, over 600 MB) fail with AWSPowerShellModuleNotSupported; name the AWS.Tools.*
        modules for the services you use instead. Alias: -Module.
    .PARAMETER MissingModuleAction
        What to do with a module (or dependency) that is not available locally, forwarded to
        New-LambdaPSRuntimeProject: Save (default; download into a temporary folder that is deleted
        afterwards), Install (also install it for the current user), or Stop (fail with
        ModuleNotFoundLocally). See Save-LambdaPSModule.
    .PARAMETER ModuleRepository
        The PSResourceGet repositories to download non-AWS.Tools modules from, in order (for example
        an internal mirror). When omitted, every registered repository is searched in priority order,
        so a same-named package in a higher-priority feed would be used. AWS.Tools modules always come
        from the AWS.Tools.zip that AWS.Tools.Installer downloads; when the installer itself must be
        fetched, it comes from these repositories (PSGallery when this is omitted) and, on Windows, only
        when its Authenticode signature is valid. Every name, or pattern with `*` wildcards, must match
        a registered PSResourceGet repository, or the deploy stops with ModuleRepositoryNotFound before
        anything is downloaded.
    .PARAMETER Region
        The AWS region to deploy into. When omitted, the region AWS.Tools would use: the shell's
        default (Set-DefaultAWSRegion, including one a calling script set for itself), the
        -ProfileName profile's region, the default profile's region, AWS_REGION, the AWS_PROFILE
        profile's region, or the instance or container's.
        AWS_DEFAULT_REGION is not read. With none of those it fails with RegionNotResolved. Region
        names are lowercase, so a region given in another case (US-EAST-1) is used as us-east-1.
    .PARAMETER ProfileName
        The name of the AWS credential profile to use, as for any AWS.Tools cmdlet. When no credential
        parameter is given, credentials set with Set-AWSCredential are used, including ones a calling
        script set for itself; otherwise AWS.Tools resolves them the usual way: environment variables,
        the default profile, or the instance or container role. A profile that is not found (in
        -ProfileLocation, or the default credential stores) fails with ProfileNotFound before any AWS
        call.
    .PARAMETER ProfileLocation
        The location of the shared credentials file, as for any AWS.Tools cmdlet. Used with
        -ProfileName.
    .PARAMETER Credential
        An AWSCredentials object to use, as for any AWS.Tools cmdlet (for example from
        Get-AWSCredential, or (Use-STSRole ...).Credentials).
    .PARAMETER RepositoryName
        The ECR repository name to push the runtime image to. Optional; defaults to -RuntimeName. If
        the runtime name is not a valid ECR repository name, the deploy fails asking for an explicit
        -RepositoryName rather than altering the name.
    .PARAMETER RuntimeAlias
        The runtime alias to create or repoint. Required: every function bound to it runs the new
        version from its next cold start. Tab completion offers 'default' (the alias
        New-LambdaPSFunctionDeployment binds to unless told otherwise) and the runtime's existing
        aliases. ASCII letters, digits, '_', '.' and '-', not starting or ending with '.' or '-', and at
        most 147 characters together with -RuntimeName. Alias names are case-sensitive.
    .PARAMETER RuntimeVersion
        The runtime version label / image tag to publish. Defaults to <pwsh release>-<n>, for example
        7.6.9-1, where n is one more than the highest n for that release among the runtime's versions
        and the repository's image tags (1 when there is none), so every run publishes a new version and
        never reuses the name of a removed version, whose image tag stays. Naming it lists the
        runtime's versions and the repository's images, which needs lambda:ListRuntimeVersions and
        ecr:DescribeImages. A name you give is used as is, and one the runtime already has stops the
        deploy with RuntimeVersionExists. It must be valid as both a runtime
        version name and an image tag: ASCII letters, digits, '_', '.' and '-', not starting or ending
        with '.' or '-', and at most 63 characters together with -RuntimeName (the default name too).
        Version names are case-sensitive: 'V1' and 'v1' are different versions.
    .PARAMETER Architecture
        The target architectures: x86_64 (linux/amd64), arm64 (linux/arm64), or both. Both builds one
        image per architecture under a manifest list, so functions of either architecture can use the
        alias. When omitted, a new runtime, or one with no alias yet, gets both (x86_64 for a
        -ProjectPath scaffolded before 1.1.0, or an exact -PowerShellVersion release with no pinned
        tarball hash for both). A Docker build for both falls back to x86_64, with a warning, when no
        buildx builder here can build both (see -DockerBuilder). Pass -Architecture x86_64, arm64 to
        fail with DockerBuilderNotAvailable instead. An existing
        runtime gets the architectures of -RuntimeAlias's version, or for a new alias what all its
        aliases serve when they serve the same, else x86_64. Lambda doesn't let an alias that serves both move to a version for
        one, so pass -Architecture x86_64 for a new runtime that must stay on one.
        After publishing, the architectures the service reads from the image are checked: one missing
        (for example a builder that cannot emit linux/arm64) stops the deploy before the alias is moved. New-LambdaPSFunctionDeployment reads
        the same architecture from the alias's version, adopts it when -Architecture is not given, and refuses a
        mismatch -- Lambda also rejects a mismatched function when it is created, but checking first
        means the error names the runtime alias.
        When -RuntimeAlias already points at a version that supports an architecture the new version
        does not, the deploy stops with AliasArchitectureDropped before anything is built, under
        -WhatIf too, because Lambda refuses an alias move that drops an architecture.
    .PARAMETER BuildMethod
        Auto (default): Docker when docker and buildx are installed and the daemon answers, else the
        no-Docker builder. It also uses the no-Docker builder when docker's buildx builder lists
        no -Architecture platform, for example with no emulator registered, and always for both
        architectures, unless the Dockerfile of -ProjectPath was edited, which only Docker can build.
        Docker or NoDocker: that one only.
    .PARAMETER DockerBuilder
        Docker builds only: the buildx builder to use. Auto ignores it whenever it picks the no-Docker
        builder (see -BuildMethod), so pass -BuildMethod Docker with it. Without it, a Docker build
        for both picks one as Build-LambdaPSRuntimeImage's help says.
    .PARAMETER ProjectPath
        Where to scaffold the runtime-image project (alias -Path). Without it, the project is scaffolded
        in a new temp folder, removed when the deploy ends, and the result's ProjectPath is empty.
        A runtime project this module scaffolded (a lambdaps-runtime.json marker with Target CMR) is
        built as is, edits included: its Dockerfile sets the pwsh release, and its modules/ folder the
        modules. A -PowerShellVersion it doesn't match, or -IncludeModule, is a
        ProjectParameterConflict error. Any other non-empty directory is refused with TargetNotEmpty and
        left untouched.
    .PARAMETER Pull
        Refreshes the base image from its registry in both image builds, as Build-LambdaPSRuntimeImage
        -Pull does. A project this deploy scaffolds is always built with -Pull, so a new runtime
        version gets the current base image; -Pull matters only for an existing -ProjectPath project.
        A no-Docker build always reads the base image from its registry.
    .OUTPUTS
        AWS.ToolExtras.LambdaPSRuntime.RuntimeDeployment

        Architectures lists the architectures built; Architecture is the first (x86_64 for both). RuntimeArn is the runtime's ARN, to bind functions to. PowerShellVersion is the pwsh release
        the image installs (for example 7.6.9), which -PowerShellVersion takes back. ImageDigest is the digest of the pushed image (the manifest list for both), which the version is published
        by (empty, with a warning, when buildx reports none and the version is published by tag).
        ModulesStaged lists every module baked into the runtime image, as
        AWS.ToolExtras.LambdaPSRuntime.StagedModule objects (Name, and Version as a [version]),
        including the dependencies followed from -IncludeModule. RuntimeArn, ImageDigest and
        ModulesStaged are empty under -WhatIf, and for the stages skipped when one is declined under
        -Confirm; the object is still returned. RuntimeAlias is the alias requested: it was moved only
        when its stage ran, and declining that stage alone is warned about with the command that points it.
        PreviousRuntimeVersion is the version the alias pointed at before the deploy (empty when the
        alias is new).
    .EXAMPLE
        New-LambdaPSRuntimeDeployment -RuntimeName my-powershell-runtime -PowerShellVersion 7.6.* -RuntimeAlias default -Region us-east-1 -InformationAction Continue

        Runs the full flow with the ECR repository defaulted to the runtime name, alias 'default', the
        newest pwsh 7.6 release, a version named after it (for example 7.6.9-1), and, for a new
        runtime, both architectures, showing a progress line as each stage completes.
    .EXAMPLE
        New-LambdaPSRuntimeDeployment -RuntimeName my-ps -PowerShellVersion 7.6.* -RuntimeAlias test -Region us-east-1 -RepositoryName rt -IncludeModule @{ ModuleName = 'AWS.Tools.S3'; RequiredVersion = '5.0.274' } -Architecture arm64 -WhatIf

        Previews an arm64 deployment to the 'rt' repository, behind alias 'test', that would bake
        AWS.Tools.S3 5.0.274 in, without changing anything.
    #>
    [CmdletBinding(SupportsShouldProcess, PositionalBinding = $false)]
    [OutputType('AWS.ToolExtras.LambdaPSRuntime.RuntimeDeployment')]
    # -Credential is an Amazon.Runtime.AWSCredentials, as on every AWS.Tools cmdlet, not a PSCredential
    # or a password. It is typed [object] so the module binds no SDK type, and AWS.Tools validates it.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUsePSCredentialType', '',
        Justification = 'AWS.Tools -Credential takes an AWSCredentials object, not a PSCredential.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', '',
        Justification = 'AWS.Tools -Credential takes an AWSCredentials object, not a password string.')]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateNotNullOrWhiteSpace()]
        # Options = 'None': ValidatePattern ignores case by default, and runtime names are lowercase.
        [ValidatePattern('^[a-z0-9](?:[a-z0-9_.-]{0,126})?[a-z0-9]\z', Options = 'None', ErrorMessage = "'{0}' is not a valid runtime name (lowercase letters, digits, '_', '.' and '-', 2 to 128 characters, starting and ending with a letter or digit).")]
        [string]$RuntimeName,

        [Parameter(Mandatory)]
        [SupportsWildcards()]
        [ValidatePattern('\A(0|[1-9][0-9]*)\.((0|[1-9][0-9]*)(\.(0|[1-9][0-9]*|\*))?|\*)\z', ErrorMessage = "'{0}' is not a PowerShell version such as 7.6.9, 7.6.* or 7.*.")]
        [string]$PowerShellVersion,

        [Parameter()]
        [Alias('Module')]
        [Microsoft.PowerShell.Commands.ModuleSpecification[]]$IncludeModule = @(),

        [Parameter()]
        [ValidateSet('Save', 'Install', 'Stop')]
        [string]$MissingModuleAction = 'Save',

        [Parameter()]
        [ValidateNotNullOrWhiteSpace()]
        [string[]]$ModuleRepository,

        [Parameter()]
        [ValidateNotNullOrWhiteSpace()]
        [string]$Region,

        [Parameter()]
        [ValidateNotNullOrWhiteSpace()]
        [string]$ProfileName,

        [Parameter()]
        [ValidateNotNullOrWhiteSpace()]
        [string]$ProfileLocation,

        [Parameter()]
        [ValidateNotNull()]
        [object]$Credential,

        [Parameter()]
        [ValidateNotNullOrWhiteSpace()]
        [string]$RepositoryName,

        [Parameter(Mandatory)]
        [ValidateNotNullOrWhiteSpace()]
        # Options = 'None': ignoring case, U+212A KELVIN SIGN would match 'k', which the service refuses.
        [ValidatePattern('^[A-Za-z0-9_](?:[A-Za-z0-9_.-]{0,126}[A-Za-z0-9_])?\z', Options = 'None', ErrorMessage = "'{0}' is not a valid runtime alias name (letters, digits, '_', '.' and '-', up to 128 characters, not starting or ending with '.' or '-').")]
        [string]$RuntimeAlias,

        [Parameter()]
        [ValidateNotNullOrWhiteSpace()]
        # Options = 'None': ignoring case, U+212A KELVIN SIGN would match 'k', which the service refuses.
        [ValidatePattern('^[A-Za-z0-9_](?:[A-Za-z0-9_.-]{0,126}[A-Za-z0-9_])?\z', Options = 'None', ErrorMessage = "'{0}' is not a valid runtime version name and image tag (letters, digits, '_', '.' and '-', up to 128 characters, not starting or ending with '.' or '-').")]
        [string]$RuntimeVersion,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [ValidateSet('x86_64', 'arm64')]
        [string[]]$Architecture,

        [Parameter()]
        [Alias('Path')]
        [ValidateNotNullOrWhiteSpace()]
        [string]$ProjectPath,

        [Parameter()]
        [ValidateSet('Auto', 'Docker', 'NoDocker')]
        [string]$BuildMethod = 'Auto',

        [Parameter()]
        [ValidateNotNullOrWhiteSpace()]
        [string]$DockerBuilder,

        [switch]$Pull
    )

    # AWS is reached only through AWS.Tools cmdlets: the state-changing calls are wrapped in small
    # private seams (Initialize-LambdaPSEcrRepository, Publish-LambdaPSRuntimeVersion,
    # Set-LambdaPSRuntimeAlias) and the read-only preflight calls the cmdlets directly, so the whole
    # flow is unit testable offline. No AWS SDK type is bound directly.
    try {
        # First, so the finally never reads a caller's variable of the same name.
        $temporaryProject = [string]::IsNullOrWhiteSpace($ProjectPath)
        $requested = Split-LambdaPSPowerShellVersion -PowerShellVersion $PowerShellVersion
        $PowerShellVersion, $PwshVersion = $requested.Line, $requested.Release
        # Credential parameters the caller gave, passed to every seam that calls AWS.
        $credentialParameter = Get-LambdaPSCredentialParameter -BoundParameters $PSBoundParameters -SessionState $PSCmdlet.SessionState
        if (-not $PSBoundParameters.ContainsKey('Region')) {
            $Region = Resolve-LambdaPSRegion -CredentialParameter $credentialParameter -SessionState $PSCmdlet.SessionState
        }
        # AWS region names are lowercase. The ECR pull grant is matched against the runtime ARN Lambda
        # sends, which carries the lowercase name, so a region given in another case is lowercased here,
        # before it is used in any ARN, image URI or call.
        $Region = $Region.ToLowerInvariant()
        # An unmapped -PowerShellVersion fails here, before any toolchain or AWS check.
        $null = Resolve-LambdaPSPwshVersion -PowerShellVersion $PowerShellVersion -PwshVersion $PwshVersion
        # The API takes 128 characters for each name, but Lambda leaves a version or alias CREATING when
        # it and the runtime name are longer than this together. Remove the alias check once Lambda creates
        # aliases up to the 128-character limit (PowerShell-803).
        $assertNameLength = {
            param([string]$Kind, [string]$Name, [int]$Max, [string]$Parameter, [string]$ErrorId)
            $total = $RuntimeName.Length + $Name.Length
            if ($total -gt $Max) {
                $PSCmdlet.ThrowTerminatingError(
                    [System.Management.Automation.ErrorRecord]::new(
                        [System.ArgumentException]::new(
                            ("Runtime name '$RuntimeName' and $Kind name '$Name' total $total characters, and Lambda " +
                             "can't create the $Kind when they total more than $Max. Use a shorter -RuntimeName or " +
                             "-$Parameter. Nothing was created."), $Parameter),
                        $ErrorId, [System.Management.Automation.ErrorCategory]::InvalidArgument, $Name))
            }
        }
        & $assertNameLength 'alias' $RuntimeAlias 147 'RuntimeAlias' 'RuntimeAliasNameTooLong'
        if ($PSBoundParameters.ContainsKey('RuntimeVersion')) { & $assertNameLength 'version' $RuntimeVersion 63 'RuntimeVersion' 'RuntimeVersionNameTooLong' }

        # The project is scaffolded again on every deploy, so nothing in the current location is kept.
        if ($temporaryProject) {
            $ProjectPath = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "$RuntimeName-runtime-$([System.IO.Path]::GetRandomFileName())")
        }
        # A full path, so the result still names the project after a Set-Location.
        $ProjectPath = Resolve-LambdaPSPath -Path $ProjectPath

        # Resolve the ECR repository: an explicit -RepositoryName wins; otherwise default to the runtime name.
        # A defaulted name that is not a valid ECR repository name is a hard error asking for an explicit
        # -RepositoryName, so the name is never silently altered.
        $repositoryDefaulted = -not $PSBoundParameters.ContainsKey('RepositoryName')
        $effectiveRepository = if ($repositoryDefaulted) { $RuntimeName } else { $RepositoryName }
        if (-not (Test-LambdaPSEcrRepositoryName -Name $effectiveRepository)) {
            $message = if ($repositoryDefaulted) {
                "Runtime name '$RuntimeName' is not a valid ECR repository name, so it cannot be used as the default repository. Pass an explicit -RepositoryName (lowercase letters and digits, 2-256 characters, in '/'-separated parts where letters or digits are joined by one '.', one '_', two '_', or any number of '-')."
            }
            else {
                "Repository '$RepositoryName' is not a valid ECR repository name (lowercase letters and digits, 2-256 characters, in '/'-separated parts where letters or digits are joined by one '.', one '_', two '_', or any number of '-')."
            }
            $PSCmdlet.ThrowTerminatingError(
                [System.Management.Automation.ErrorRecord]::new(
                    [System.ArgumentException]::new($message, 'RepositoryName'),
                    'InvalidRepositoryName', [System.Management.Automation.ErrorCategory]::InvalidArgument, $effectiveRepository))
        }

        # Stage 1 scaffolds into -ProjectPath unless it holds a runtime-image project this module scaffolded
        # (a lambdaps-runtime.json marker with Target CMR); a file, or any other non-empty directory
        # (including a function or layer project), is refused here, before anything is read from or
        # created in AWS.
        $existingMarker = $null
        if (Test-Path -LiteralPath $ProjectPath -PathType Leaf) {
            $PSCmdlet.ThrowTerminatingError(
                [System.Management.Automation.ErrorRecord]::new(
                    [System.IO.IOException]::new("-ProjectPath '$ProjectPath' is a file, not a directory. Nothing was created."),
                    'TargetIsFile', [System.Management.Automation.ErrorCategory]::InvalidArgument, $ProjectPath))
        }
        if (Test-Path -LiteralPath $ProjectPath -PathType Container) {
            # A folder that cannot be listed is not an empty one; refuse it here, before any AWS call,
            # as the scaffolder (Assert-LambdaPSScaffoldPath) would.
            try { $existingItems = @(Get-ChildItem -LiteralPath $ProjectPath -Force -ErrorAction Stop) }
            catch {
                $PSCmdlet.ThrowTerminatingError(
                    [System.Management.Automation.ErrorRecord]::new(
                        [System.UnauthorizedAccessException]::new(
                            ("Target '$ProjectPath' cannot be listed, so it cannot be checked for files the scaffold " +
                             "would write over: $($_.Exception.Message) Choose a directory you can read."), $_.Exception),
                        'TargetNotReadable', [System.Management.Automation.ErrorCategory]::PermissionDenied, $ProjectPath))
            }
            $existingMarker = Get-LambdaPSProjectMarker -Path $ProjectPath
            if ($null -ne $existingMarker -and [string]::IsNullOrWhiteSpace([string]$existingMarker.Target)) {
                $PSCmdlet.ThrowTerminatingError(
                    [System.Management.Automation.ErrorRecord]::new(
                        [System.IO.IOException]::new(
                            ("-ProjectPath '$ProjectPath' is not a runtime project scaffolded by this module (its " +
                             'lambdaps-runtime.json names no target), so it is not used. Pass an empty or new ' +
                             'directory, or remove its contents first. Nothing was created.')),
                        'TargetNotEmpty', [System.Management.Automation.ErrorCategory]::ResourceExists, $ProjectPath))
            }
            if ($null -ne $existingMarker -and $existingMarker.Target -ne 'CMR') {
                $PSCmdlet.ThrowTerminatingError(
                    [System.Management.Automation.ErrorRecord]::new(
                        [System.IO.IOException]::new(
                            ("-ProjectPath '$ProjectPath' holds a '$($existingMarker.Target)' project, not a runtime " +
                             'image project, so it is not used. Pass an empty or new directory. Nothing was created.')),
                        'TargetNotEmpty', [System.Management.Automation.ErrorCategory]::ResourceExists, $ProjectPath))
            }
            if ($null -eq $existingMarker -and $existingItems.Count -gt 0) {
                $PSCmdlet.ThrowTerminatingError(
                    [System.Management.Automation.ErrorRecord]::new(
                        [System.IO.IOException]::new(
                            ("-ProjectPath '$ProjectPath' is not empty and is not a runtime project scaffolded by " +
                             'this module (it has no lambdaps-runtime.json), so it is not used. Pass an empty ' +
                             'or new directory, or remove its contents first. Nothing was created.')),
                        'TargetNotEmpty', [System.Management.Automation.ErrorCategory]::ResourceExists, $ProjectPath))
            }
        }
        # A runtime project this module scaffolded is built as is, so edits to it ship. Its Dockerfile
        # says which pwsh it installs.
        $existingProject = -not $temporaryProject -and $null -ne $existingMarker
        $projectPredatesBoth = $existingProject -and (Test-LambdaPSLegacyProject -Marker $existingMarker)
        # Only Docker builds an edited Dockerfile.
        $dockerfileEdited = $existingProject -and (Test-LambdaPSDockerfileModified -Path $ProjectPath)
        if ($existingProject) {
            $dockerfilePath = [System.IO.Path]::Combine($ProjectPath, 'Dockerfile')
            $dockerfileText = if (Test-Path -LiteralPath $dockerfilePath -PathType Leaf) { [System.IO.File]::ReadAllText($dockerfilePath) } else { '' }
            $projectPwshVersion = if ($dockerfileText -match '(?m)^ARG PWSH_VERSION=(\d+\.\d+\.\d+)\s*$') { $Matches[1] }
            $conflict = if (-not $projectPwshVersion) { "its Dockerfile has no 'ARG PWSH_VERSION=<x.y.z>' line" }
            elseif (-not $projectPwshVersion.StartsWith("$PowerShellVersion.")) { "its Dockerfile installs pwsh $projectPwshVersion, not a PowerShell $PowerShellVersion release" }
            elseif ($existingMarker.PowerShellVersion -and $existingMarker.PowerShellVersion -ne $PowerShellVersion) { "it is a PowerShell $($existingMarker.PowerShellVersion) project, not $PowerShellVersion" }
            elseif ($PwshVersion -and $PwshVersion -ne $projectPwshVersion) { "it installs pwsh $projectPwshVersion, not $PwshVersion" }
            elseif ($PSBoundParameters.ContainsKey('IncludeModule')) { "-IncludeModule stages modules only in a new project; this one ships its modules/ folder (add modules there with Save-LambdaPSModule)" }
            if ($conflict) {
                $PSCmdlet.ThrowTerminatingError(
                    [System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new(
                            ("-ProjectPath '$ProjectPath' is a runtime project, which is built as is, but $conflict. " +
                             'Change the parameters to match it, or pass a new -ProjectPath, or none. Nothing was created.')),
                        'ProjectParameterConflict', [System.Management.Automation.ErrorCategory]::InvalidArgument, $ProjectPath))
            }
        }

        # Preflight (read-only; always runs, even under -WhatIf).
        # The pwsh lookup reads Microsoft's package repository, so it runs after the local checks.
        Write-Verbose 'Preflight: check the runtime and the Docker build toolchain.'
        # The pwsh release and a both-architecture default are shown even without -InformationAction Continue,
        # since an unchanged command can install a new release; an -InformationAction the caller gives still applies.
        $shownInformation = @{}
        if (-not $PSBoundParameters.ContainsKey('InformationAction')) { $shownInformation.InformationAction = 'Continue' }
        $lambdaCoreConfig = Get-LambdaPSClientConfig -Service LambdaCore
        $runtimeExists = $true
        # The alias as read for a new version; it stays null when the runtime or the alias does not exist.
        $currentAlias = $null
        try {
            $null = Get-LMCRuntime -RuntimeName $RuntimeName -Region $Region -ClientConfig $lambdaCoreConfig @credentialParameter -ErrorAction Stop
        }
        catch {
            if (Test-LambdaPSServiceError -ErrorRecord $_ -ErrorCode 'ResourceNotFoundException') {
                $runtimeExists = $false
            }
            elseif (Test-LambdaPSServiceError -ErrorRecord $_ -ErrorCode 'AccessDeniedException') {
                $PSCmdlet.ThrowTerminatingError((New-LambdaPSRuntimeAccessDeniedError -RuntimeName $RuntimeName -Region $Region -Exception $_.Exception))
            }
            else {
                throw
            }
        }
        # An alias's own Compatibility can lag its version's after a move to a wider version, so it
        # is used only when the version is not found.
        $getAliasArchitecture = {
            param($Alias)
            $aliasVersion = $null
            try { $aliasVersion = Get-LMCRuntimeVersion -RuntimeName $RuntimeName -Name ([string]$Alias.RuntimeVersion) -Region $Region -ClientConfig $lambdaCoreConfig @credentialParameter -ErrorAction Stop }
            catch {
                if (-not (Test-LambdaPSServiceError -ErrorRecord $_ -ErrorCode 'ResourceNotFoundException')) {
                    $serviceText = $_.Exception.Message.Trim()
                    if ($serviceText -and $serviceText -notmatch '[.!?]["'')\]]*\z') { $serviceText += '.' }
                    $serviceDetail = if ($serviceText) { ": $serviceText" } else { '.' }
                    throw [System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new(
                            ("Could not read version '$($Alias.RuntimeVersion)' of alias '$RuntimeAlias' of runtime '$RuntimeName' in region " +
                             "'$Region' to check its architecture$serviceDetail Nothing was built or pushed."), $_.Exception),
                        'RuntimeAliasCheckFailed', [System.Management.Automation.ErrorCategory]::ReadError, "$RuntimeName/$RuntimeAlias")
                }
            }
            [string[]]$architecture = Get-LambdaPSReportedArchitecture -Compatibility $aliasVersion.Compatibility
            if ($architecture.Count -eq 0) { $architecture = Get-LambdaPSReportedArchitecture -Compatibility $Alias.Compatibility }
            [PSCustomObject]@{ Architecture = $architecture; Version = $aliasVersion }
        }
        # Lambda never lets an alias drop an architecture, so a default never widens an existing runtime's
        # aliases: a new runtime gets both, and an existing one keeps what its aliases serve. This read only
        # picks the default; the alias check below fails closed.
        $architectureDefaulted = -not $PSBoundParameters.ContainsKey('Architecture')
        $getDefaultArchitecture = {
            param($Alias)
            try { (& $getAliasArchitecture $Alias).Architecture }
            catch { Get-LambdaPSReportedArchitecture -Compatibility $Alias.Compatibility }
        }
        $defaultAlias = $null
        if ($runtimeExists -and $architectureDefaulted) {
            try { $defaultAlias = Get-LMCRuntimeAlias -RuntimeName $RuntimeName -Name $RuntimeAlias -Region $Region -ClientConfig $lambdaCoreConfig @credentialParameter -ErrorAction Stop }
            catch { Write-Verbose "Could not read alias '$RuntimeAlias' to pick its architectures: $($_.Exception.Message)" }
        }
        $noAlias = -not $runtimeExists
        if ($architectureDefaulted) {
            [string[]]$aliasSets = @()
            if ($runtimeExists -and $null -eq $defaultAlias) {
                try {
                    $aliases = @(Get-LMCRuntimeAliasList -RuntimeName $RuntimeName -Region $Region -ClientConfig $lambdaCoreConfig @credentialParameter -ErrorAction Stop |
                            Where-Object { [string]$_.State -ne 'PENDING_DELETION' })
                    # A runtime left without an alias, for example by a first deploy that stopped before the alias, has nothing to widen.
                    $noAlias = $aliases.Count -eq 0
                    $aliasSets = @($aliases | ForEach-Object { @((& $getDefaultArchitecture $_) | Sort-Object -Descending) -join ',' } | Select-Object -Unique)
                }
                catch {
                    Write-Warning ("Could not list the aliases of runtime '$RuntimeName' (lambda:ListRuntimeAliases), so this builds x86_64. " +
                        "Pass -Architecture to choose: $($_.Exception.Message)")
                }
            }
            [string[]]$defaultArchitecture = if ($noAlias) {
                $exactRelease = if ($existingProject) { $projectPwshVersion } else { $PwshVersion }
                if ($projectPredatesBoth) {
                    Write-Verbose "Building x86_64 only, as 1.0 did, since '$ProjectPath' was scaffolded before 1.1.0."
                    'x86_64'
                }
                # An exact release without both tarball hashes builds x86_64 from the RPM, as in 1.0.
                elseif ($exactRelease -and @('x86_64', 'arm64' | Where-Object { [string]::IsNullOrWhiteSpace((Get-LambdaPSPwshArchiveHash -PwshVersion $exactRelease -Architecture $_)) }).Count -gt 0) {
                    Write-Verbose "Building x86_64 only, since pwsh $exactRelease has no pinned tarball hash for both architectures."
                    'x86_64'
                }
                else { 'x86_64', 'arm64' }
            }
            elseif ($null -ne $defaultAlias) { & $getDefaultArchitecture $defaultAlias }
            # A new alias takes the architectures all the runtime's aliases serve; when they differ, 1.0's
            # x86_64, since promoting a wider version into another alias would widen that alias for good.
            elseif ($aliasSets.Count -eq 1) { $aliasSets[0] -split ',' }
            # An alias whose version reports no architecture is taken as x86_64.
            $Architecture = if ($defaultArchitecture) { $defaultArchitecture } else { 'x86_64' }
        }
        $Architecture = @('x86_64', 'arm64') | Where-Object { $Architecture -contains $_ }
        if ($architectureDefaulted -and $Architecture.Count -gt 1 -and $noAlias) {
            Write-Information ("Preflight: building for x86_64 and arm64, since runtime '$RuntimeName' has no alias yet. Lambda doesn't " +
                'let an alias that serves both move to a version for one; pass -Architecture x86_64 to build one.') -Tags 'LambdaPSDeploy' @shownInformation
        }
        $buildMethodResolved = Resolve-LambdaPSBuildMethod -BuildMethod $BuildMethod -Architecture $Architecture -DockerfileModified:$dockerfileEdited
        $noDocker = $buildMethodResolved.Method -eq 'NoDocker'
        $releaseParams = @{
            PowerShellVersion = $PowerShellVersion
            PwshVersion       = $PwshVersion
            InstallSource     = if ($Architecture -contains 'arm64' -or $noDocker) { 'PinnedArchive' } else { 'PackageRepository' }
            Architecture      = $Architecture
        }
        $pwshRelease = if ($existingProject) { [PSCustomObject]@{ Version = $projectPwshVersion; Source = 'Project' } } else { Resolve-LambdaPSPwshRelease @releaseParams }
        $resolvedPwshVersion = $pwshRelease.Version
        $pwshSource = switch ($pwshRelease.Source) {
            'Project' { 'the Dockerfile in -ProjectPath' }
            'Parameter' { '-PowerShellVersion' }
            'PackageRepository' { "the newest PowerShell $PowerShellVersion release in Microsoft's package repository" }
            default { "the newest PowerShell $PowerShellVersion release this module pins" }
        }
        # An arm64 image installs pwsh from a tarball checked against a pinned SHA256. Without one the
        # build can only fail, after Stage 1 has scaffolded, so refuse here, under -WhatIf too.
        # A kept project's Docker build uses its Dockerfile's hashes, checked below; the no-Docker build uses
        # the module's pinned hashes, checked here.
        if ($Architecture -contains 'arm64' -and -not ($existingProject -and -not $noDocker) -and [string]::IsNullOrWhiteSpace((Get-LambdaPSPwshArchiveHash -PwshVersion $resolvedPwshVersion -Architecture arm64))) {
            $pinnedArm64 = @($script:Config.pwsh.ArchiveSha256.Keys | Where-Object {
                    $_.StartsWith("$PowerShellVersion.") -and
                    -not [string]::IsNullOrWhiteSpace((Get-LambdaPSPwshArchiveHash -PwshVersion $_ -Architecture arm64)) } |
                Sort-Object { [version]$_ })
            $pinnedList = if ($pinnedArm64.Count -gt 0) { " ($($pinnedArm64 -join ', '))" } else { '' }
            $PSCmdlet.ThrowTerminatingError(
                [System.Management.Automation.ErrorRecord]::new(
                    [System.InvalidOperationException]::new(
                        ("pwsh $resolvedPwshVersion has no pinned SHA256 for its arm64 tarball, so an arm64 runtime " +
                         "image cannot be built for it. Use -Architecture x86_64, or a -PowerShellVersion release with a pinned " +
                         "arm64 hash$pinnedList. Nothing was created.")),
                    'PwshArm64HashNotPinned', [System.Management.Automation.ErrorCategory]::InvalidArgument, $resolvedPwshVersion))
        }
        if ($noDocker -and $Architecture -contains 'x86_64' -and [string]::IsNullOrWhiteSpace((Get-LambdaPSPwshArchiveHash -PwshVersion $resolvedPwshVersion -Architecture x86_64))) {
            $PSCmdlet.ThrowTerminatingError((New-LambdaPSPwshX64HashNotPinnedError -PwshVersion $resolvedPwshVersion))
        }
        # Docker installs both tarballs for arm64 or both, and the build for both runs after the ECR repository exists.
        if ($existingProject -and -not $noDocker -and $Architecture -contains 'arm64') {
            if ($dockerfileText.Contains('__PWSH_ARM64_SHA256__')) {
                $PSCmdlet.ThrowTerminatingError(
                    [System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new(
                            ("The Dockerfile in '$ProjectPath' has no SHA256 for the pwsh $resolvedPwshVersion arm64 tarball (__PWSH_ARM64_SHA256__ " +
                             'is still a placeholder). Use -Architecture x86_64, or replace the placeholder with the SHA256 of the official ' +
                             "powershell-$resolvedPwshVersion-linux-arm64.tar.gz. Nothing was created.")),
                        'PwshArm64HashNotPinned', [System.Management.Automation.ErrorCategory]::InvalidArgument, $ProjectPath))
            }
            if ($dockerfileText.Contains('__PWSH_X64_SHA256__')) {
                $PSCmdlet.ThrowTerminatingError((New-LambdaPSPwshX64HashNotPinnedError -PwshVersion $resolvedPwshVersion))
            }
        }
        # An exact or kept release is not looked up above; say when the line has a newer one.
        $newerRelease = ''
        if ($pwshRelease.Source -in 'Parameter', 'Project') {
            # An arm64 or no-Docker image can install only a release whose tarball SHA256 the module pins.
            $newest = if ($releaseParams.InstallSource -eq 'PinnedArchive') {
                @($script:Config.pwsh.ArchiveSha256.Keys | Where-Object {
                        $release = $_
                        $release.StartsWith("$PowerShellVersion.", [System.StringComparison]::Ordinal) -and
                        @($Architecture | Where-Object { [string]::IsNullOrWhiteSpace((Get-LambdaPSPwshArchiveHash -PwshVersion $release -Architecture $_)) }).Count -eq 0 } |
                    Sort-Object { [version]$_ }) | Select-Object -Last 1
            }
            # An x86_64 exact release was already looked up, to check that the repository has it.
            elseif ($pwshRelease.PSObject.Properties.Name -contains 'Newest') { $pwshRelease.Newest }
            else {
                try { Get-LambdaPSPwshRepositoryRelease -PowerShellVersion $PowerShellVersion | Select-Object -Last 1 }
                catch { Write-Verbose "Could not check for a pwsh release newer than ${resolvedPwshVersion}: $($_.Exception.Message)" }
            }
            if ($newest -and [version]$newest -gt [version]$resolvedPwshVersion) {
                $newerRelease = " The newest PowerShell $PowerShellVersion release is $newest."
            }
        }
        Write-Information "Preflight: the image installs pwsh $resolvedPwshVersion ($pwshSource).$newerRelease" -Tags 'LambdaPSDeploy' @shownInformation
        if ($noDocker) {
            # Shown by default when Auto chose it, since the image differs from a Docker build.
            $noDockerInformation = if ($BuildMethod -eq 'Auto') { $shownInformation } else { @{} }
            Write-Information 'Preflight: building without Docker (AWS.OCI.Builder).' -Tags 'LambdaPSDeploy' @noDockerInformation
            # Load the library now, so a missing or conflicting copy fails before anything is created.
            $null = Import-LambdaPSOciBuilder
            # A kept project is built as is, so an edited Dockerfile fails DockerfileModified here, not after
            # the ECR repository exists.
            if ($existingProject) { foreach ($platformArchitecture in $Architecture) { $null = Get-LambdaPSOciImagePlan -Path $ProjectPath -Architecture $platformArchitecture } }
        }
        else {
            $runtimeProbe = $buildMethodResolved.ContainerRuntime
            Write-Information "Preflight: using '$($runtimeProbe.Name)' at '$($runtimeProbe.Path)' ($($runtimeProbe.BuildxVersion))." -Tags 'LambdaPSDeploy'
        }

        # Account id + image URI (read-only; safe to resolve for the -WhatIf preview).
        $stsConfig = Get-LambdaPSClientConfig -Service STS
        $accountId = (Get-STSCallerIdentity -Region $Region -ClientConfig $stsConfig @credentialParameter -ErrorAction Stop).Account
        $partition = Get-LambdaPSPartition -Region $Region
        # The runtime's ARN, known before the runtime exists: the ECR pull grant is scoped to it.
        $runtimeArnForGrant = "arn:$($partition.Name):lambda:${Region}:${accountId}:runtime/$RuntimeName"

        # Runtime preflight (read-only; always runs, even under -WhatIf). Without it, each of these
        # surfaces only at publish or later, AFTER the scaffold, the ECR repository and the image push.
        # - Region: where CMR is not offered, the service answers GetRuntime with AccessDeniedException
        #   ("Unable to determine service/operation name to be authorized"), the same code as a real IAM
        #   denial. Message text is not a stable contract, so both causes are named. No region list is
        #   hard-coded: the set of regions that offer CMR changes over time.
        # - Version: versions are immutable, and creating an existing one is refused only after the push
        #   has moved its image tag. GetRuntimeVersion answers a missing version with
        #   ResourceNotFoundException, so one read answers the question.
        # - Alias: Lambda refuses to move an alias to a version that drops one of its architectures, so
        #   the alias is read and such a move is refused before anything is created.
        # - Version name: the default <pwsh release>-<n> is one past the highest n the runtime or its
        #   repository's image tags have, so running the same command again publishes a new version.
        $runtimeVersionDefaulted = -not $PSBoundParameters.ContainsKey('RuntimeVersion')
        if ($runtimeVersionDefaulted) { $RuntimeVersion = "$resolvedPwshVersion-1" }
        $versionNames = @()
        if ($runtimeExists -and $runtimeVersionDefaulted) {
            try {
                $versionNames = @(Get-LMCRuntimeVersionList -RuntimeName $RuntimeName -Region $Region -ClientConfig $lambdaCoreConfig @credentialParameter -ErrorAction Stop |
                        ForEach-Object { [string]$_.Name })
            }
            catch {
                $serviceText = $_.Exception.Message.Trim()
                if ($serviceText -and $serviceText -notmatch '[.!?]["'')\]]*\z') { $serviceText += '.' }
                $serviceDetail = if ($serviceText) { ": $serviceText" } else { '.' }
                $PSCmdlet.ThrowTerminatingError(
                    [System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new(
                            ("Could not list the versions of runtime '$RuntimeName' in region '$Region' to name the new " +
                             "one$serviceDetail Pass -RuntimeVersion to name it yourself. Nothing was built or pushed."), $_.Exception),
                        'RuntimeVersionListFailed', [System.Management.Automation.ErrorCategory]::ReadError, $RuntimeName))
            }
        }
        if ($runtimeVersionDefaulted) {
            # Removing a version leaves its image tag, and the deploy never pushes over a tag. An
            # archived image keeps its tag too.
            try {
                $versionNames += @(Get-ECRImageMetadata -RepositoryName $effectiveRepository -Filter_TagStatus TAGGED -Filter_ImageStatus ANY -MaxResult 1000 -Region $Region -ClientConfig (Get-LambdaPSClientConfig -Service ECR) @credentialParameter -ErrorAction Stop |
                        ForEach-Object { $_.ImageTags })
            }
            catch {
                if (-not (Test-LambdaPSServiceError -ErrorRecord $_ -ErrorCode 'RepositoryNotFoundException')) {
                    $serviceText = $_.Exception.Message.Trim()
                    if ($serviceText -and $serviceText -notmatch '[.!?]["'')\]]*\z') { $serviceText += '.' }
                    $serviceDetail = if ($serviceText) { ": $serviceText" } else { '.' }
                    $PSCmdlet.ThrowTerminatingError(
                        [System.Management.Automation.ErrorRecord]::new(
                            [System.InvalidOperationException]::new(
                                ("Could not list the image tags of ECR repository '$effectiveRepository' in region '$Region' to name " +
                                 "the new version$serviceDetail Nothing was built or pushed."), $_.Exception),
                            'RuntimeImageTagCheckFailed', [System.Management.Automation.ErrorCategory]::ReadError, $effectiveRepository))
                }
            }
            # Version names are case-sensitive. Up to 9 digits, so n stays an [int]. A both build's
            # per-architecture tags count too, so a run that pushed only those doesn't wedge the name.
            $versionPattern = "\A$([regex]::Escape($resolvedPwshVersion))-([0-9]{1,9})(?:-x86_64|-arm64)?\z"
            $highest = 0
            foreach ($name in $versionNames) {
                if ($name -cmatch $versionPattern -and [int]$Matches[1] -gt $highest) { $highest = [int]$Matches[1] }
            }
            $RuntimeVersion = "$resolvedPwshVersion-$($highest + 1)"
        }
        if ($runtimeVersionDefaulted) { & $assertNameLength 'version' $RuntimeVersion 63 'RuntimeVersion' 'RuntimeVersionNameTooLong' }
        if ($runtimeExists) {
            # For the RuntimeVersionExists advice only, so every read is best effort: an alias that is missing
            # or cannot be read gives no architectures, and a failed read of its version falls back to the
            # alias's own. An alias already on -RuntimeVersion needs no architecture check.
            $getAliasAdviceInfo = {
                $info = [PSCustomObject]@{ OnVersion = $false; Architecture = [string[]]@() }
                try {
                    $alias = Get-LMCRuntimeAlias -RuntimeName $RuntimeName -Name $RuntimeAlias -Region $Region -ClientConfig $lambdaCoreConfig @credentialParameter -ErrorAction Stop
                    # Version names are case-sensitive.
                    $info.OnVersion = [string]$alias.RuntimeVersion -ceq $RuntimeVersion
                    if (-not $info.OnVersion) {
                        # Assigned inside the try: a try statement's output would turn an empty array into $null.
                        try { $info.Architecture = (& $getAliasArchitecture $alias).Architecture }
                        catch { $info.Architecture = Get-LambdaPSReportedArchitecture -Compatibility $alias.Compatibility }
                    }
                }
                catch { Write-Verbose "Could not read alias '$RuntimeAlias' for the advice: $($_.Exception.Message)" }
                $info
            }
            $existingVersion = $null
            # Fail closed: a version that could not be read is not proof the version is new, and
            # carrying on would push over an existing version's image tag. Only not-found means new.
            try {
                $existingVersion = Get-LMCRuntimeVersion -RuntimeName $RuntimeName -Name $RuntimeVersion -Region $Region -ClientConfig $lambdaCoreConfig @credentialParameter -ErrorAction Stop
            }
            catch {
                if (-not (Test-LambdaPSServiceError -ErrorRecord $_ -ErrorCode 'ResourceNotFoundException')) {
                    # The service's text is a sentence of its own: ended with a full stop unless it has one
                    # (a closing quote or bracket may follow it), and left out when it is empty.
                    $serviceText = $_.Exception.Message.Trim()
                    if ($serviceText -and $serviceText -notmatch '[.!?]["'')\]]*\z') { $serviceText += '.' }
                    $serviceDetail = if ($serviceText) { ": $serviceText" } else { '.' }
                    $PSCmdlet.ThrowTerminatingError(
                        [System.Management.Automation.ErrorRecord]::new(
                            [System.InvalidOperationException]::new(
                                ("Could not read version '$RuntimeVersion' of runtime '$RuntimeName' in region '$Region' " +
                                 "to check that it is new$serviceDetail Nothing was built or pushed."), $_.Exception),
                            'RuntimeVersionCheckFailed', [System.Management.Automation.ErrorCategory]::ReadError, $RuntimeName))
                }
            }
            if ($existingVersion) {
                $state = [string]$existingVersion.State
                # A run that published the version but failed at the alias stage is not finished by
                # running again, which publishes another version, so for an ACTIVE version name the
                # alias command that completes it -- unless its image is another architecture, which is
                # why a run stops before the alias (RuntimeImageArchitectureMismatch). A version reporting none is treated as publish does.
                [string[]]$existingArchitecture = Get-LambdaPSReportedArchitecture -Compatibility $existingVersion.Compatibility
                $aliasAdvice = if ($state -eq 'ACTIVE' -and $existingArchitecture.Count -gt 0 -and @($Architecture | Where-Object { $existingArchitecture -notcontains $_ }).Count -gt 0) {
                    " Its image is [$($existingArchitecture -join ', ')], not [$($Architecture -join ', ')]."
                }
                elseif ($state -eq 'ACTIVE') {
                    # Lambda refuses to move an alias to a version that lacks one of its architectures, so
                    # Update-LMCRuntimeAlias is advised only when the version keeps them all. A version that
                    # reports no architecture gets the advice, and the refusal stands either way.
                    $aliasInfo = & $getAliasAdviceInfo
                    [string[]]$aliasArchitecture = $aliasInfo.Architecture
                    [string[]]$droppedArchitecture = @()
                    if ($existingArchitecture.Count -gt 0) {
                        $droppedArchitecture = @($aliasArchitecture | Where-Object { $existingArchitecture -notcontains $_ })
                    }
                    if ($aliasInfo.OnVersion) {
                        " Alias '$RuntimeAlias' already points at it."
                    }
                    elseif ($droppedArchitecture.Count -gt 0) {
                        (" Alias '$RuntimeAlias' cannot be moved to it: Lambda refuses an alias move that drops " +
                         "[$($droppedArchitecture -join ', ')]. With the new -RuntimeVersion, pass -Architecture " +
                         "$($aliasArchitecture -join ',') or another -RuntimeAlias.")
                    }
                    else {
                        (" If an earlier run published it but did not move the alias, run Update-LMCRuntimeAlias " +
                         "-RuntimeName $RuntimeName -Name $RuntimeAlias -RuntimeVersion $RuntimeVersion -Region $Region" +
                         "$(Get-LambdaPSCredentialArgumentText -CredentialParameter $credentialParameter) " +
                         '(New-LMCRuntimeAlias if the alias does not exist yet).')
                    }
                }
                elseif ($state -eq 'CREATING') {
                    # An earlier run may have stopped while the version was still being created (for example
                    # RuntimeVersionTimeout); running again publishes another version, so give the commands that finish this one.
                    # The version may not report its architecture yet, so the alias is checked against -Architecture.
                    [string[]]$aliasArchitecture = (& $getAliasAdviceInfo).Architecture
                    [string[]]$droppedArchitecture = @($aliasArchitecture | Where-Object { $Architecture -notcontains $_ })
                    if ($droppedArchitecture.Count -gt 0) {
                        (" It is still being created, and alias '$RuntimeAlias' cannot be moved to it: Lambda refuses an alias move " +
                         "that drops [$($droppedArchitecture -join ', ')]. With the new -RuntimeVersion, pass -Architecture $($aliasArchitecture -join ',') or another -RuntimeAlias.")
                    }
                    else {
                        $commandArguments = "-Region $Region$(Get-LambdaPSCredentialArgumentText -CredentialParameter $credentialParameter)"
                        (" It is still being created; check with Get-LMCRuntimeVersion -RuntimeName $RuntimeName -Name $RuntimeVersion $commandArguments. " +
                         "Once it is ACTIVE and its Compatibility.Architectures is [$($Architecture -join ', ')], point the alias at it with " +
                         "Update-LMCRuntimeAlias -RuntimeName $RuntimeName -Name $RuntimeAlias -RuntimeVersion $RuntimeVersion $commandArguments " +
                         '(New-LMCRuntimeAlias if the alias does not exist yet).')
                    }
                }
                else { '' }
                $PSCmdlet.ThrowTerminatingError(
                    [System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new(
                            ("Runtime '$RuntimeName' already has version '$RuntimeVersion' ($state). Runtime versions are " +
                             'immutable, so pass a new -RuntimeVersion. Nothing was built or pushed, so the image that ' +
                             "version '$RuntimeVersion' runs is untouched.$aliasAdvice")),
                        'RuntimeVersionExists', [System.Management.Automation.ErrorCategory]::ResourceExists, $RuntimeVersion))
            }

            # Lambda refuses to move an alias to a version that lacks one of its architectures, so refuse
            # here, before anything is built, and under -WhatIf too. This runs only for a new version: an
            # existing one is refused above. A missing alias is fine: the deploy creates it.
            $currentAlias = $null
            try {
                $currentAlias = Get-LMCRuntimeAlias -RuntimeName $RuntimeName -Name $RuntimeAlias -Region $Region -ClientConfig $lambdaCoreConfig @credentialParameter -ErrorAction Stop
            }
            catch {
                # Only not-found means the deploy creates the alias; any other failure stops it here.
                if (-not (Test-LambdaPSServiceError -ErrorRecord $_ -ErrorCode 'ResourceNotFoundException')) {
                    $serviceText = $_.Exception.Message.Trim()
                    if ($serviceText -and $serviceText -notmatch '[.!?]["'')\]]*\z') { $serviceText += '.' }
                    $serviceDetail = if ($serviceText) { ": $serviceText" } else { '.' }
                    $PSCmdlet.ThrowTerminatingError(
                        [System.Management.Automation.ErrorRecord]::new(
                            [System.InvalidOperationException]::new(
                                ("Could not read alias '$RuntimeAlias' of runtime '$RuntimeName' in region '$Region' to check " +
                                 "its architecture$serviceDetail Nothing was built or pushed."), $_.Exception),
                            'RuntimeAliasCheckFailed', [System.Management.Automation.ErrorCategory]::ReadError, "$RuntimeName/$RuntimeAlias"))
                }
            }
            # Lambda resolves an alias scheduled for deletion as if it were missing, for days.
            if ([string]$currentAlias.State -eq 'PENDING_DELETION') {
                $PSCmdlet.ThrowTerminatingError(
                    [System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new(
                            ("Alias '$RuntimeAlias' of runtime '$RuntimeName' is scheduled for deletion. Pass another " +
                             '-RuntimeAlias, or run again once Lambda has purged it. Nothing was built or pushed.')),
                        'RuntimeAliasPendingDeletion', [System.Management.Automation.ErrorCategory]::ResourceUnavailable, "$RuntimeName/$RuntimeAlias"))
            }
            if ($null -ne $currentAlias) {
                $aliasLookup = try { & $getAliasArchitecture $currentAlias } catch { $PSCmdlet.ThrowTerminatingError($_) }
                [string[]]$aliasArchitecture = $aliasLookup.Architecture
                # Any architecture the alias supports that the new version does not is dropped,
                # including one of a version that supports both.
                [string[]]$droppedArchitecture = @($aliasArchitecture | Where-Object { $Architecture -notcontains $_ })
                if ($droppedArchitecture.Count -gt 0) {
                    $PSCmdlet.ThrowTerminatingError(
                        [System.Management.Automation.ErrorRecord]::new(
                            [System.InvalidOperationException]::new(
                                ("Alias '$RuntimeAlias' of runtime '$RuntimeName' points at a version for [$($aliasArchitecture -join ', ')], " +
                                 "and Lambda refuses to move it to a version for [$($Architecture -join ', ')], which drops " +
                                 "[$($droppedArchitecture -join ', ')]. Pass -Architecture $($aliasArchitecture -join ','), leave it out, or pass another " +
                                 '-RuntimeAlias. Nothing was built or pushed.')),
                            'AliasArchitectureDropped', [System.Management.Automation.ErrorCategory]::InvalidOperation, "$RuntimeName/$RuntimeAlias"))
                }
                if ($Architecture.Count -gt 1 -and $aliasArchitecture.Count -eq 1) {
                    Write-Information ("Preflight: alias '$RuntimeAlias' moves from a version for [$($aliasArchitecture -join ', ')] to one for both. " +
                        "Lambda doesn't let an alias that serves both move back to a version for one.") -Tags 'LambdaPSDeploy' @shownInformation
                }
                # A pinned release is a fallback (or arm64's newest hash), so it must not downgrade an
                # alias that an earlier run moved to a newer release of the same line and architecture.
                # The release is read from the version's release note, which the deploy writes, or else
                # from a default <release>-<n> name.
                $aliasRelease = $null
                if ($pwshRelease.Source -eq 'Pinned') {
                    $aliasVersionName = [string]$currentAlias.RuntimeVersion
                    # The architecture check above read the alias's version; a version not found has no note.
                    if ($null -ne $aliasLookup.Version -and [string]$aliasLookup.Version.ReleaseNotes -cmatch '\Apwsh ([0-9]+\.[0-9]+\.[0-9]+)\z') { $aliasRelease = $Matches[1] }
                    if (-not $aliasRelease -and $aliasVersionName -cmatch '\A([0-9]+\.[0-9]+\.[0-9]+)-[0-9]+\z') { $aliasRelease = $Matches[1] }
                    if ($aliasRelease -and -not $aliasRelease.StartsWith("$PowerShellVersion.", [System.StringComparison]::Ordinal)) { $aliasRelease = $null }
                }
                if ($aliasRelease -and [version]$aliasRelease -gt [version]$resolvedPwshVersion) {
                    # A no-Docker x86_64 build can install only pinned tarballs, so it cannot keep an RPM-only release.
                    # A build for both installs only pinned tarballs, so only a module update can keep an unpinned release.
                    $keep = if (@($Architecture).Count -gt 1 -and @('x86_64', 'arm64' | Where-Object { [string]::IsNullOrWhiteSpace((Get-LambdaPSPwshArchiveHash -PwshVersion $aliasRelease -Architecture $_)) }).Count -gt 0) {
                        'Update AWS.ToolExtras.LambdaPSRuntime to keep it'
                    }
                    elseif ($noDocker -and $Architecture -contains 'x86_64' -and [string]::IsNullOrWhiteSpace((Get-LambdaPSPwshArchiveHash -PwshVersion $aliasRelease -Architecture x86_64))) {
                        'Build with Docker (-BuildMethod Docker) to keep it'
                    }
                    else { "Pass -PowerShellVersion $aliasRelease to keep it" }
                    $PSCmdlet.ThrowTerminatingError(
                        [System.Management.Automation.ErrorRecord]::new(
                            [System.InvalidOperationException]::new(
                                ("Alias '$RuntimeAlias' of runtime '$RuntimeName' runs pwsh $aliasRelease, newer than the " +
                                 "pinned release $resolvedPwshVersion this deploy would install. $keep, or pass -PowerShellVersion " +
                                 "$resolvedPwshVersion to move back. Nothing was built or pushed.")),
                            'PwshReleaseOlderThanAlias', [System.Management.Automation.ErrorCategory]::InvalidOperation, $resolvedPwshVersion))
                }
            }
        }

        $imageUri = "$accountId.dkr.ecr.$Region.$($partition.DnsSuffix)/$effectiveRepository`:$RuntimeVersion"
        Write-Information "Target image URI: $imageUri" -Tags 'LambdaPSDeploy'
        # Version names are case-sensitive, so it is kept as read.
        $previousRuntimeVersion = if ($null -ne $currentAlias) { [string]$currentAlias.RuntimeVersion }
        # Image tag: an immutable repository refuses a push over a tag only after the build, and a
        # mutable one moves the tag off the image a version may run. A missing repository has no tags.
        # A no-Docker build for both architectures also tags each architecture's image.
        $imageTags = @($RuntimeVersion)
        if ($noDocker -and $Architecture.Count -gt 1) { $imageTags += @($Architecture | ForEach-Object { "$RuntimeVersion-$_" }) }
        foreach ($imageTag in $imageTags) {
            $existingImage = $null
            try {
                $existingImage = Get-ECRImageMetadata -RepositoryName $effectiveRepository -ImageId @{ ImageTag = $imageTag } -Region $Region -ClientConfig (Get-LambdaPSClientConfig -Service ECR) @credentialParameter -ErrorAction Stop
            }
            catch {
                if (-not (Test-LambdaPSServiceError -ErrorRecord $_ -ErrorCode 'ImageNotFoundException', 'RepositoryNotFoundException')) {
                    $serviceText = $_.Exception.Message.Trim()
                    if ($serviceText -and $serviceText -notmatch '[.!?]["'')\]]*\z') { $serviceText += '.' }
                    $serviceDetail = if ($serviceText) { ": $serviceText" } else { '.' }
                    $PSCmdlet.ThrowTerminatingError(
                        [System.Management.Automation.ErrorRecord]::new(
                            [System.InvalidOperationException]::new(
                                ("Could not read ECR repository '$effectiveRepository' in region '$Region' to check that it has no " +
                                 "image tagged '$imageTag'$serviceDetail Nothing was built or pushed."), $_.Exception),
                            'RuntimeImageTagCheckFailed', [System.Management.Automation.ErrorCategory]::ReadError, $effectiveRepository))
                }
            }
            if ($existingImage) {
                $PSCmdlet.ThrowTerminatingError(
                    [System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new(
                            ("ECR repository '$effectiveRepository' in region '$Region' already has an image tagged '$imageTag'. " +
                             'The deploy never pushes over a tag, so pass a new -RuntimeVersion. Nothing was built or pushed. ' +
                             "If no runtime version runs that image, free the tag with Remove-ECRImageBatch -RepositoryName " +
                             "$effectiveRepository -ImageId @{ ImageTag = '$imageTag' } -Region $Region" +
                             "$(Get-LambdaPSCredentialArgumentText -CredentialParameter $credentialParameter).")),
                        'RuntimeImageTagExists', [System.Management.Automation.ErrorCategory]::ResourceExists, $imageTag))
            }
        }

        # ModulesStaged is read from the scaffolded project's modules/ folder after Stage 1 -- what the
        # image will actually contain, including transitive dependencies -- not from -IncludeModule. It
        # stays empty under -WhatIf, because nothing was scaffolded.
        $modulesStaged = @()
        $runtimeArn = $null
        $imageDigest = $null
        $publishUri = $imageUri

        # Stage 1: Scaffold and stage modules. Module staging is delegated to the scaffolder:
        # -IncludeModule is forwarded to New-LambdaPSRuntimeProject, which copies them from the local
        # machine. This is the ONLY module handling in this cmdlet. An existing project is not touched.
        Write-Verbose $(if ($existingProject) { "Stage 1: Build the runtime project at '$ProjectPath' as is." } else { "Stage 1: Scaffold runtime project at '$ProjectPath'." })
        $scaffoldAction = "Scaffold PowerShell $PowerShellVersion runtime project"
        # The stage confirms once for everything under it, so say when that includes installing
        # missing modules into the current user's module path, which outlives the deploy.
        if ($MissingModuleAction -eq 'Install' -and @($IncludeModule).Count -gt 0) {
            $scaffoldAction += ', installing missing modules for the current user'
        }
        $scaffoldParams = @{
            Path                = $ProjectPath
            PowerShellVersion   = $resolvedPwshVersion
            IncludeModule       = $IncludeModule
            MissingModuleAction = $MissingModuleAction
            WarningAction       = 'SilentlyContinue'
            WarningVariable     = 'scaffoldWarnings'
        }
        if ($ModuleRepository) { $scaffoldParams.ModuleRepository = $ModuleRepository }
        # Each stage needs the one before it, so once a stage is declined under -Confirm the later ones
        # are skipped, with a warning, rather than run against output this run never produced (a stale
        # project, an image tag left by an earlier run, a version that was not published).
        $declinedStage = $null
        try {
            if ($existingProject) {
                $modulesStaged = Get-LambdaPSStagedModule -Path ([System.IO.Path]::Combine($ProjectPath, 'modules'))
            }
            elseif ($PSCmdlet.ShouldProcess($ProjectPath, $scaffoldAction)) {
                $null = New-LambdaPSRuntimeProject @scaffoldParams -Confirm:$false
                $modulesStaged = Get-LambdaPSStagedModule -Path ([System.IO.Path]::Combine($ProjectPath, 'modules'))
                Write-Information "Scaffolded runtime project at '$ProjectPath'." -Tags 'LambdaPSDeploy'
            }
            elseif ($WhatIfPreference) {
                # Preview the scaffold too: it runs every local check a real run makes (pwsh version,
                # module pins, dependencies, availability) and fails the preview the same way.
                $null = New-LambdaPSRuntimeProject @scaffoldParams -WhatIf
            }
            else { $declinedStage = 'scaffold' }
        }
        finally {
            # Shown even when the scaffold fails, since they may explain it. The advice to pin an arm64
            # hash by hand doesn't apply: an arm64 deploy without one was refused in preflight, and the
            # amd64 image doesn't use it.
            foreach ($warning in $scaffoldWarnings) {
                if ($warning.Message -notlike 'No SHA256 is pinned for the pwsh * arm64 tarball*') { Write-Warning $warning.Message }
            }
        }

        # Stage 2: Build the image locally, then ensure the ECR repo, then push. Building first means a
        # failed build (for example a package that cannot install for the target platform) stops before
        # anything exists in AWS; creating the repository first would leave an empty one behind. A Docker
        # build for both has no local build, so it fails after the repository exists.
        # The push build reuses BuildKit's cache from the local build, so it only exports and pushes.
        Write-Verbose "Stage 2: Build image, ensure ECR repository, push image."
        if ($declinedStage) {
            Write-Warning "Skipped building and pushing the image, because the $declinedStage stage was declined."
        }
        elseif ($PSCmdlet.ShouldProcess($imageUri, "Build image, ensure ECR repository '$effectiveRepository' and its Lambda pull grant, and push image")) {
            if ($noDocker) {
                # No local build to stop on first: preflight checked that the project fits the recipe.
                $null = Initialize-LambdaPSEcrRepository -RepositoryName $effectiveRepository -AccountId $accountId -RuntimeArn $runtimeArnForGrant -Region $Region -CredentialParameter $credentialParameter -SkipDockerLogin -Confirm:$false
                $pushed = Build-LambdaPSRuntimeImage -Path $ProjectPath -Architecture $Architecture -ImageUri $imageUri -BuildMethod NoDocker -Region $Region @credentialParameter -Confirm:$false
            }
            else {
                # A project scaffolded here builds FROM the public Lambda base image, which can't be local-only,
                # and the deploy is online anyway, so pulling only stops a stale cached base from shipping.
                $pullBase = $Pull -or -not $existingProject
                # The builder is picked before anything exists in AWS. With none for both, a new runtime whose
                # architectures were defaulted builds x86_64, as 1.0 did; anything else fails.
                $builderParameter = @{}
                try {
                    $builder = Resolve-LambdaPSDockerBuilder -Path $buildMethodResolved.ContainerRuntime.Path -Platform @($Architecture | ForEach-Object { if ($_ -eq 'arm64') { 'linux/arm64' } else { 'linux/amd64' } }) -DockerBuilder $DockerBuilder -NeedsEmulation:($dockerfileEdited -or $projectPredatesBoth)
                    if ($builder) { $builderParameter.DockerBuilder = $builder }
                }
                catch {
                    if (($_.FullyQualifiedErrorId -split ',')[0] -ne 'DockerBuilderNotAvailable' -or -not ($architectureDefaulted -and $noAlias)) { throw }
                    Write-Warning ("$($_.Exception.Message -replace ' Pass -DockerBuilder.*\z', '') So this builds x86_64 only. Pass -DockerBuilder with a " +
                        'buildx builder that can build both, or -Architecture x86_64 to build one without this warning.')
                    $Architecture = @('x86_64')
                }
                # Preflight resolved Docker; resolving Auto again could pick NoDocker past its no-Docker checks.
                # A local docker image store holds one platform, so a build for both is only pushed.
                if ($Architecture.Count -eq 1) {
                    $null = Build-LambdaPSRuntimeImage -Path $ProjectPath -Architecture $Architecture -Tag "$effectiveRepository`:$RuntimeVersion" -BuildMethod Docker -Pull:$pullBase @builderParameter -Confirm:$false
                }
                $null = Initialize-LambdaPSEcrRepository -RepositoryName $effectiveRepository -AccountId $accountId -RuntimeArn $runtimeArnForGrant -Region $Region -CredentialParameter $credentialParameter -Confirm:$false
                $pushed = Build-LambdaPSRuntimeImage -Path $ProjectPath -Architecture $Architecture -ImageUri $imageUri -BuildMethod Docker -Pull:$pullBase @builderParameter -Region $Region @credentialParameter -Confirm:$false
            }
            # Publish exactly the image just pushed: by digest, so a tag moved in between cannot change
            # what the version runs. The tag is the fallback when buildx reported no digest.
            if ($null -ne $pushed -and $pushed.ImageDigest) {
                $imageDigest = $pushed.ImageDigest
                $publishUri = "$($imageUri.Substring(0, $imageUri.LastIndexOf(':')))@$imageDigest"
            }
            else {
                Write-Warning ("buildx did not report the pushed image's digest, so version '$RuntimeVersion' is " +
                    "published by the tag '$imageUri'. The service records the digest the tag points at when it publishes.")
            }
            Write-Information "Built and pushed image '$imageUri'." -Tags 'LambdaPSDeploy'
        }
        elseif (-not $WhatIfPreference) { $declinedStage = 'build and push' }

        # Stage 3: Publish the runtime version.
        Write-Verbose "Stage 3: Publish version '$RuntimeVersion' of runtime '$RuntimeName'."
        if ($declinedStage) {
            Write-Warning "Skipped publishing the runtime version, because the $declinedStage stage was declined."
        }
        elseif ($PSCmdlet.ShouldProcess($RuntimeName, "$(if (-not $runtimeExists) { "Create runtime '$RuntimeName' and publish" } else { 'Publish' }) Lambda runtime version '$RuntimeVersion' from image '$publishUri'")) {
            $publishParams = @{
                RuntimeName    = $RuntimeName
                ImageUri       = $publishUri
                RuntimeVersion = $RuntimeVersion
                RuntimeAlias   = $RuntimeAlias
                Architecture   = $Architecture
                ReleaseNote    = "pwsh $resolvedPwshVersion"
                Region         = $Region
            }
            $published = Publish-LambdaPSRuntimeVersion @publishParams -CredentialParameter $credentialParameter -Confirm:$false
            # The publish returns the VERSION's ARN (.../runtime/<name>/version/<v>); functions bind to the runtime's.
            $runtimeArn = $published.Arn -replace '/version/[^/]+$', ''
            Write-Information "Published runtime '$RuntimeName' version '$RuntimeVersion'." -Tags 'LambdaPSDeploy'
        }
        elseif (-not $WhatIfPreference) { $declinedStage = 'publish' }

        # Stage 4: Point the alias at the published version.
        Write-Verbose "Stage 4: Point alias '$RuntimeAlias' at '$RuntimeVersion'."
        # Declined or failed, this stage leaves the version published and a rerun refused, so name the one
        # command that moves or creates the alias. The preflight read says which.
        $aliasCommand = if ($null -ne $currentAlias) { 'Update-LMCRuntimeAlias' } else { 'New-LMCRuntimeAlias' }
        $aliasCommandLine = ("$aliasCommand -RuntimeName $RuntimeName -Name $RuntimeAlias -RuntimeVersion $RuntimeVersion " +
            "-Region $Region$(Get-LambdaPSCredentialArgumentText -CredentialParameter $credentialParameter)")
        if ($declinedStage) {
            Write-Warning "Skipped pointing alias '$RuntimeAlias' at '$RuntimeVersion', because the $declinedStage stage was declined."
        }
        elseif ($PSCmdlet.ShouldProcess("$RuntimeName/$RuntimeAlias", "Point alias at $RuntimeVersion$(if ($previousRuntimeVersion) { " (from $previousRuntimeVersion)" })")) {
            $aliasParams = @{
                RuntimeName    = $RuntimeName
                RuntimeAlias   = $RuntimeAlias
                RuntimeVersion = $RuntimeVersion
                Region         = $Region
            }
            try {
                $null = Set-LambdaPSRuntimeAlias @aliasParams -CredentialParameter $credentialParameter -Confirm:$false
            }
            catch {
                $PSCmdlet.ThrowTerminatingError(
                    [System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new(
                            ("Runtime '$RuntimeName' version '$RuntimeVersion' is published and ACTIVE, but alias '$RuntimeAlias' " +
                             "could not be pointed at it. The version exists, so running the deploy again is refused; " +
                             "point the alias with $aliasCommandLine. $($_.Exception.Message)"),
                            $_.Exception),
                        'RuntimeAliasUpdateFailed', [System.Management.Automation.ErrorCategory]::WriteError, "$RuntimeName/$RuntimeAlias"))
            }
            Write-Information "Pointed alias '$RuntimeAlias' at '$RuntimeVersion'." -Tags 'LambdaPSDeploy'
        }
        elseif (-not $WhatIfPreference) {
            Write-Warning ("Alias '$RuntimeAlias' was not pointed at '$RuntimeVersion', because that stage was declined. " +
                "Point it later with $aliasCommandLine.")
        }

        [PSCustomObject]@{
            PSTypeName             = 'AWS.ToolExtras.LambdaPSRuntime.RuntimeDeployment'
            RuntimeName            = $RuntimeName
            RuntimeArn             = $runtimeArn
            PowerShellVersion      = $resolvedPwshVersion
            Region                 = $Region
            RepositoryName         = $effectiveRepository
            ImageUri               = $imageUri
            ImageDigest            = $imageDigest
            RuntimeVersion         = $RuntimeVersion
            RuntimeAlias           = $RuntimeAlias
            PreviousRuntimeVersion = $previousRuntimeVersion
            Architecture           = $Architecture[0]
            Architectures          = [string[]]$Architecture
            ModulesStaged          = $modulesStaged
            ProjectPath            = if ($temporaryProject) { $null } else { $ProjectPath }
        }
    }
    catch {
        # Rethrow from this cmdlet: a helper's terminating error otherwise ends only the
        # statement that called it, and this cmdlet would carry on to its next step.
        $PSCmdlet.ThrowTerminatingError($_)
    }
    finally {
        if ($temporaryProject -and $ProjectPath) { Remove-Item -LiteralPath $ProjectPath -Recurse -Force -Confirm:$false -WhatIf:$false -ErrorAction SilentlyContinue }
    }
}
