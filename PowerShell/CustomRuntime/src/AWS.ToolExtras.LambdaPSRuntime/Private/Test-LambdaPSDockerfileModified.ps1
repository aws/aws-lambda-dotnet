function Test-LambdaPSDockerfileModified {
    <#
    .SYNOPSIS
        Returns whether a project's Dockerfile is not the one the module scaffolded for it, so only Docker can build it.
    .DESCRIPTION
        Asks Get-LambdaPSOciImagePlan, which compares the Dockerfile with the template rendered for the project's
        marker. A problem the plan finds after the Dockerfile matched (a missing runtime file, or a .dockerignore
        pattern it can't read) returns $false, so the build reports it itself. Any other error, such as a marker
        the template can't be rendered for, counts as modified.
    .PARAMETER Path
        The project directory.
    .OUTPUTS
        System.Boolean
    .EXAMPLE
        Test-LambdaPSDockerfileModified -Path ./rt

        Returns $true after a RUN step was added to ./rt/Dockerfile.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrWhiteSpace()]
        [string]$Path
    )

    # arm64, since an x86_64 plan also refuses a release with no pinned x64 hash.
    try { $null = Get-LambdaPSOciImagePlan -Path $Path -Architecture arm64; $false }
    catch { ($_.FullyQualifiedErrorId -split ',')[0] -notin 'ProjectFileNotFound', 'ModulesFolderIgnored', 'DockerIgnorePatternUnsupported' }
}
