function Get-LambdaPSOciImagePlan {
    <#
    .SYNOPSIS
        Translates a scaffolded runtime-image or container-function project into the no-Docker image recipe.
    .DESCRIPTION
        The no-Docker build cannot run a Dockerfile's RUN steps, so it builds a fixed recipe that matches
        the scaffolded Dockerfile instead, step for step:

          1. pwsh: the official release tarball, verified against the module's pinned SHA256, on both
             architectures, unpacked into /var/runtime/powershell (a single x86_64 Docker build uses the RPM).
             The base has no libicu, so Microsoft's ICU package goes next to pwsh and the image runs with
             DOTNET_SYSTEM_GLOBALIZATION_APPLOCALICU, so cultures work as in the Docker image.
          2. PowerShellLambdaContext.dll: precompiled when a pwsh of the bundled line can run here
             (Invoke-LambdaPSOciContextPrecompile); otherwise the runtime compiles the .cs at cold start.
          3. lambda-entrypoint.sh and bootstrap (0755, BOM and CRLF stripped), runtime.ps1,
             PowerShellLambdaContext.cs and modules/ under /var/runtime.
          4. ENTRYPOINT /var/runtime/lambda-entrypoint.sh.
          5. Container only: the build context, less what .dockerignore excludes and the runtime files,
             under /var/task, and the Dockerfile's CMD.

        That holds only while the Dockerfile is the one the scaffolder wrote, so the project's Dockerfile
        is compared with the template rendered for the project's marker (and, for a Container project,
        the handler its CMD names). Any other edit (an extra RUN dnf install, a different base image) is
        refused with DockerfileModified, which names both ways forward. This reads files only.
    .PARAMETER Path
        The project directory (resolved, with a Dockerfile).
    .PARAMETER Architecture
        The target architecture: x86_64 or arm64.
    .PARAMETER OnWindows
        Whether the host is Windows. Defaults to $IsWindows; tests pass it to cover the other platform.
    .OUTPUTS
        System.Management.Automation.PSCustomObject

        Target, PwshVersion, Architecture, Platform, BaseImage, Entrypoint, Cmd, Environment, RuntimeFiles
        and FunctionFiles (each file a LocalPath, ContainerPath, Executable and Normalize).
    .EXAMPLE
        Get-LambdaPSOciImagePlan -Path ./rt -Architecture arm64

        Returns the recipe for an arm64 runtime image of ./rt.
    #>
    [CmdletBinding()]
    [OutputType([System.Management.Automation.PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrWhiteSpace()]
        [string]$Path,

        [Parameter(Mandatory)]
        [ValidateSet('x86_64', 'arm64')]
        [string]$Architecture,

        [Parameter()]
        [bool]$OnWindows = $IsWindows
    )

    $root = Resolve-LambdaPSPath -Path $Path
    $dockerfilePath = [System.IO.Path]::Combine($root, 'Dockerfile')
    $marker = Get-LambdaPSProjectMarker -Path $root
    $newModified = {
        param([string]$Reason)
        [System.Management.Automation.ErrorRecord]::new(
            [System.InvalidOperationException]::new(
                ("The no-Docker build cannot build '$root': $Reason It builds only the Dockerfile the module scaffolds, because " +
                 'it cannot run RUN steps. Build with -BuildMethod Docker, or re-scaffold the project and move your changes ' +
                 'into modules/ or the function folder.')),
            'DockerfileModified', [System.Management.Automation.ErrorCategory]::InvalidData, $dockerfilePath)
    }
    if ($null -eq $marker -or @('CMR', 'Container') -notcontains $marker.Target -or [string]::IsNullOrWhiteSpace($marker.PwshVersion)) {
        throw (& $newModified 'it has no lambdaps-runtime.json naming a CMR or Container target and its pwsh version.')
    }
    $target = if ($marker.Target -eq 'Container') { 'Container' } else { 'CMR' }
    if ($Architecture -eq 'x86_64' -and [string]::IsNullOrWhiteSpace((Get-LambdaPSPwshArchiveHash -PwshVersion $marker.PwshVersion -Architecture x86_64))) {
        throw (New-LambdaPSPwshX64HashNotPinnedError -PwshVersion $marker.PwshVersion)
    }

    # The Dockerfile must be the rendered template. A Container project's CMD may name another handler,
    # so the template is rendered for the handler the CMD names. Comments are left out of the comparison:
    # they don't change the image, and the template's comments name the handler it was scaffolded with.
    $normalize = { param([string]$Text) ((($Text.TrimStart([char]0xFEFF) -replace "`r`n", "`n") -split "`n" | Where-Object { -not $_.TrimStart().StartsWith('#') }) -join "`n").TrimEnd() }
    $actual = & $normalize ([System.IO.File]::ReadAllText($dockerfilePath))
    $handler = 'handler.ps1'
    if ($target -eq 'Container') {
        if ($actual -notmatch '(?m)^CMD \[ "([A-Za-z][A-Za-z0-9_-]*\.ps1)" \]$') {
            throw (& $newModified 'its Dockerfile has no CMD [ "<handler>.ps1" ] line.')
        }
        $handler = $Matches[1]
    }
    # A project scaffolded before 1.1.0 has 1.0's single-stage Dockerfile, kept in RuntimeImage1.0. A later
    # root wins, so it replaces the RuntimeImage one.
    $templateRoot = Get-LambdaPSProjectTemplateRoot -Target $target
    if (Test-LambdaPSLegacyProject -Marker $marker) {
        $templateRoot = @($templateRoot | ForEach-Object {
                $_
                if ([System.IO.Path]::GetFileName($_) -ceq 'RuntimeImage') { [System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($_), 'RuntimeImage1.0') }
            })
    }
    $renderRoot = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "lambdaps-oci-plan-$([System.IO.Path]::GetRandomFileName())")
    try {
        $templateParams = @{
            Path              = $templateRoot
            Destination       = $renderRoot
            PwshVersion       = $marker.PwshVersion
            PowerShellVersion = $marker.PowerShellVersion
            Target            = $target
            HandlerScript     = $handler
        }
        $null = New-Item -ItemType Directory -Path $renderRoot -Force -WhatIf:$false -Confirm:$false
        $null = Copy-LambdaPSProjectTemplate @templateParams -WarningAction SilentlyContinue -WhatIf:$false -Confirm:$false
        $expected = & $normalize ([System.IO.File]::ReadAllText([System.IO.Path]::Combine($renderRoot, 'Dockerfile')))
    }
    finally {
        Remove-Item -LiteralPath $renderRoot -Recurse -Force -ErrorAction SilentlyContinue -WhatIf:$false -Confirm:$false
    }
    if ($actual -cne $expected) {
        throw (& $newModified "its Dockerfile differs from the one scaffolded for pwsh $($marker.PwshVersion).")
    }
    # The tarball stage of 1.1's Dockerfile, or 1.0's only FROM.
    $baseImage = if ($actual -match '(?m)^FROM (\S+)(?: AS final-tarball)?$') { $Matches[1] }

    # Step 3: the runtime files the Dockerfile copies into /var/runtime. A Windows file has no mode, and
    # docker build from Windows adds every file as 0755, so the plan marks every file executable there.
    $runtimeFiles = [System.Collections.Generic.List[object]]::new()
    foreach ($name in 'lambda-entrypoint.sh', 'bootstrap', 'runtime.ps1', 'PowerShellLambdaContext.cs') {
        $local = [System.IO.Path]::Combine($root, $name)
        if (-not [System.IO.File]::Exists($local)) {
            throw [System.Management.Automation.ErrorRecord]::new(
                [System.IO.FileNotFoundException]::new("The project '$root' has no $name, which the image needs.", $local),
                'ProjectFileNotFound', [System.Management.Automation.ErrorCategory]::ObjectNotFound, $local)
        }
        $executable = @('lambda-entrypoint.sh', 'bootstrap') -ccontains $name
        $runtimeFiles.Add([PSCustomObject]@{ LocalPath = $local; ContainerPath = "/var/runtime/$name"; Executable = $executable -or $OnWindows; Normalize = $executable })
    }
    # COPY modules honors .dockerignore (for example **/.git) like COPY . does. It fails, as this does, when
    # the folder is missing, named in another case (the daemon matches case on every OS), or excluded.
    $modulesPath = [System.IO.Path]::Combine($root, 'modules')
    $folderNames = @([System.IO.Directory]::GetDirectories($root) | ForEach-Object { [System.IO.Path]::GetFileName($_) })
    if ($folderNames -cnotcontains 'modules') {
        $otherCase = @($folderNames | Where-Object { $_ -eq 'modules' }) | Select-Object -First 1
        $found = if ($otherCase) { " (it has '$otherCase', and the image build matches case)" } else { '' }
        throw [System.Management.Automation.ErrorRecord]::new(
            [System.IO.DirectoryNotFoundException]::new("The project '$root' has no modules folder$found, which the image needs."),
            'ProjectFileNotFound', [System.Management.Automation.ErrorCategory]::ObjectNotFound, $modulesPath)
    }
    $contextFiles = @(Select-LambdaPSBuildContextFile -Path $root)
    $ignorePath = [System.IO.Path]::Combine($root, '.dockerignore')
    if ([System.IO.File]::Exists($ignorePath) -and
        @([System.IO.Directory]::EnumerateFileSystemEntries($modulesPath)).Count -gt 0 -and
        @($contextFiles | Where-Object { $_.StartsWith('modules/', [System.StringComparison]::Ordinal) }).Count -eq 0) {
        throw [System.Management.Automation.ErrorRecord]::new(
            [System.InvalidOperationException]::new(
                "The .dockerignore in '$root' excludes modules/, which the image needs. Remove the pattern that matches it."),
            'ModulesFolderIgnored', [System.Management.Automation.ErrorCategory]::InvalidData, $ignorePath)
    }
    foreach ($relative in $contextFiles) {
        if (-not $relative.StartsWith('modules/', [System.StringComparison]::Ordinal)) { continue }
        $local = [System.IO.Path]::Combine($root, $relative.Replace('/', [System.IO.Path]::DirectorySeparatorChar))
        $runtimeFiles.Add([PSCustomObject]@{ LocalPath = $local; ContainerPath = "/var/runtime/$relative"; Executable = $OnWindows; Normalize = $false })
    }

    # Step 5: COPY . /var/task, then the rm of the runtime files.
    $functionFiles = [System.Collections.Generic.List[object]]::new()
    if ($target -eq 'Container') {
        $runtimeNames = @('lambda-entrypoint.sh', 'bootstrap', 'runtime.ps1', 'PowerShellLambdaContext.cs')
        foreach ($relative in $contextFiles) {
            if ($runtimeNames -ccontains $relative -or $relative.StartsWith('modules/', [System.StringComparison]::Ordinal)) { continue }
            $functionFiles.Add([PSCustomObject]@{
                    LocalPath     = [System.IO.Path]::Combine($root, $relative.Replace('/', [System.IO.Path]::DirectorySeparatorChar))
                    ContainerPath = "/var/task/$relative"
                    Executable    = $OnWindows
                    Normalize     = $false
                })
        }
    }

    [PSCustomObject]@{
        PSTypeName    = 'AWS.ToolExtras.LambdaPSRuntime.OciImagePlan'
        Target        = $target
        PwshVersion   = $marker.PwshVersion
        Architecture  = $Architecture
        Platform      = if ($Architecture -eq 'arm64') { 'linux/arm64' } else { 'linux/amd64' }
        BaseImage     = $baseImage
        Entrypoint    = [string[]]@('/var/runtime/lambda-entrypoint.sh')
        Cmd           = if ($target -eq 'Container') { [string[]]@($handler) } else { [string[]]@() }
        Environment   = [ordered]@{ DOTNET_SYSTEM_GLOBALIZATION_APPLOCALICU = $script:Config.pwsh.Icu.Version }
        RuntimeFiles  = $runtimeFiles.ToArray()
        FunctionFiles = $functionFiles.ToArray()
    }
}
