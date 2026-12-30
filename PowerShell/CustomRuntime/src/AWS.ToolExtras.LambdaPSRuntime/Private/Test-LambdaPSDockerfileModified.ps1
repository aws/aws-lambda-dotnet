function Test-LambdaPSDockerfileModified {
    <#
    .SYNOPSIS
        Returns whether a project's Dockerfile is not the one the module scaffolded for it, so only Docker can build it.
    .DESCRIPTION
        Asks Get-LambdaPSOciImagePlan, which compares the Dockerfile with the template rendered for the project's
        marker. A project with no marker counts as modified. Other problems (a missing modules folder, say) return
        $false, so the build reports them itself.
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
    catch { ($_.FullyQualifiedErrorId -split ',')[0] -eq 'DockerfileModified' }
}
