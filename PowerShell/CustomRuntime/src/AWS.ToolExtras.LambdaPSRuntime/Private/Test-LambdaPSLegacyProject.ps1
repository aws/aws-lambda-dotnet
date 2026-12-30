function Test-LambdaPSLegacyProject {
    <#
    .SYNOPSIS
        Returns whether a project marker comes from a module older than 1.1.0, which scaffolded the single-architecture Dockerfile.
    .PARAMETER Marker
        The project marker, as Get-LambdaPSProjectMarker returns it.
    .OUTPUTS
        System.Boolean
    .EXAMPLE
        Test-LambdaPSLegacyProject -Marker (Get-LambdaPSProjectMarker -Path ./rt)

        Returns $true for a project scaffolded by 1.0.x, whose marker records ModuleVersion 1.0.x.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNull()]
        [object]$Marker
    )

    [version]$moduleVersion = $null
    -not ($Marker.ModuleVersion -and [version]::TryParse(($Marker.ModuleVersion -replace '-.*\z'), [ref]$moduleVersion) -and $moduleVersion -ge [version]'1.1.0')
}
