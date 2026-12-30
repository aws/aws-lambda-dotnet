# InModuleScope wraps the tests at discovery, so the module is imported then too.
BeforeDiscovery {
    . ([System.IO.Path]::Combine($PSScriptRoot, 'Helpers', 'Module.ps1'))
}

BeforeAll {
    . ([System.IO.Path]::Combine($PSScriptRoot, 'Helpers', 'Module.ps1'))
}

AfterAll {
    Remove-LambdaPSTestModule
}

InModuleScope 'AWS.ToolExtras.LambdaPSRuntime' {
    Describe 'Test-LambdaPSDockerfileModified' -Tag 'Unit' {
        It 'Should return <Expected> for <Case>' -ForEach @(
            @{ Case = 'a scaffolded Dockerfile'; Edit = {}; Expected = $false }
            @{ Case = 'a scaffolded Dockerfile with a runtime file missing'
               Edit = { param($Root) Remove-Item -LiteralPath ([System.IO.Path]::Combine($Root, 'runtime.ps1')) }; Expected = $false }
            @{ Case = 'a scaffolded Dockerfile with an unsupported .dockerignore pattern'
               Edit = { param($Root) Add-Content -LiteralPath ([System.IO.Path]::Combine($Root, '.dockerignore')) -Value 'secret[12].txt' }; Expected = $false }
            @{ Case = 'an edited Dockerfile'
               Edit = { param($Root) Add-Content -LiteralPath ([System.IO.Path]::Combine($Root, 'Dockerfile')) -Value 'RUN touch /opt/x' }; Expected = $true }
            @{ Case = 'a marker the template cannot be rendered for'
               Edit = {
                   param($Root)
                   $markerPath = [System.IO.Path]::Combine($Root, 'lambdaps-runtime.json')
                   $marker = Get-Content -LiteralPath $markerPath -Raw | ConvertFrom-Json
                   $marker.PSObject.Properties.Remove('PowerShellVersion')
                   $marker | ConvertTo-Json | Set-Content -LiteralPath $markerPath
               }
               Expected = $true }
        ) {
            # Arrange
            $root = [System.IO.Path]::Combine($TestDrive, [System.IO.Path]::GetRandomFileName())
            $null = New-LambdaPSRuntimeProject -Path $root -PowerShellVersion '7.4.*' -WarningAction SilentlyContinue
            $Edit.Invoke($root)

            # Act
            $result = Test-LambdaPSDockerfileModified -Path $root

            # Assert
            $result | Should -Be $Expected
        }
    }
}
