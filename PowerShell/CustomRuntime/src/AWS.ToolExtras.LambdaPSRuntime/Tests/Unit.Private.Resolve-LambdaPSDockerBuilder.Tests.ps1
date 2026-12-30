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
    # A fake docker script answers the read-only calls from files in $TestDrive. Windows can't run it.
    Describe 'Resolve-LambdaPSDockerBuilder' -Tag 'Unit' -Skip:$IsWindows {
        BeforeAll {
            $script:both = 'linux/amd64', 'linux/arm64'
            $script:docker = [System.IO.Path]::Combine($TestDrive, 'docker')
            Set-Content -LiteralPath $script:docker -Value @"
#!/bin/sh
d='$TestDrive'
case "`$1 `$2" in
  'buildx inspect') cat "`$d/inspect"; exit 0 ;;
  'info --format') cat "`$d/store" 2>/dev/null; exit 0 ;;
esac
exit 1
"@
            chmod +x $script:docker
            $script:setDocker = {
                param([string]$Driver = 'docker', [string]$Store = '[["Backing Filesystem","xfs"]]', [string]$Platforms = 'linux/amd64, linux/386')
                Set-Content -LiteralPath ([System.IO.Path]::Combine($TestDrive, 'inspect')) -Value "Name: default`nDriver: $Driver`nPlatforms: $Platforms"
                Set-Content -LiteralPath ([System.IO.Path]::Combine($TestDrive, 'store')) -Value $Store
            }
        }

        AfterEach {
            Remove-Item -LiteralPath Env:BUILDX_BUILDER -ErrorAction SilentlyContinue
        }

        It 'Should use <Case> as given, without asking docker' -ForEach @(
            @{ Case = '-DockerBuilder'; Splat = @{ DockerBuilder = 'mine' }; Env = $null; Expected = 'mine' }
            @{ Case = 'BUILDX_BUILDER'; Splat = @{}; Env = 'ci'; Expected = 'ci' }
        ) {
            # Arrange
            if ($Env) { $env:BUILDX_BUILDER = $Env }

            # Act
            $builder = Resolve-LambdaPSDockerBuilder -Path ([System.IO.Path]::Combine($TestDrive, 'missing', 'docker')) -Platform $script:both @Splat

            # Assert
            $builder | Should -Be $Expected
        }

        It 'Should use docker''s current builder when <Case>' -ForEach @(
            @{ Case = 'one platform is built'; Platform = @('linux/arm64'); Driver = 'docker'; Store = ''; Platforms = 'linux/amd64'; Emulate = $false }
            @{ Case = 'docker buildx use selected another builder'; Platform = @('linux/amd64', 'linux/arm64'); Driver = 'docker-container'; Store = ''; Platforms = 'linux/amd64'; Emulate = $false }
            @{ Case = 'docker''s own builder is on the containerd image store'; Platform = @('linux/amd64', 'linux/arm64'); Driver = 'docker'; Store = '[["driver-type","io.containerd.snapshotter.v1"]]'; Platforms = 'linux/amd64'; Emulate = $false }
            @{ Case = 'a step needs emulation and docker''s own builder lists both'; Platform = @('linux/amd64', 'linux/arm64'); Driver = 'docker'; Store = '[["driver-type","io.containerd.snapshotter.v1"]]'; Platforms = 'linux/amd64, linux/arm64'; Emulate = $true }
        ) {
            # Arrange
            & $script:setDocker -Driver $Driver -Store $Store -Platforms $Platforms

            # Act
            $builder = Resolve-LambdaPSDockerBuilder -Path $script:docker -Platform $Platform -NeedsEmulation:$Emulate

            # Assert
            $builder | Should -BeNullOrEmpty
        }

        It 'Should raise DockerBuilderNotAvailable when <Case>' -ForEach @(
            @{ Case = 'docker''s own builder is on the classic image store'; Store = '[["Backing Filesystem","xfs"]]'; Emulate = $false }
            @{ Case = 'a step needs emulation that docker''s own builder lacks'; Store = '[["driver-type","io.containerd.snapshotter.v1"]]'; Emulate = $true }
        ) {
            # Arrange
            & $script:setDocker -Store $Store

            # Act / Assert
            { Resolve-LambdaPSDockerBuilder -Path $script:docker -Platform $script:both -NeedsEmulation:$Emulate } |
                Should -Throw -ErrorId 'DockerBuilderNotAvailable' -ExpectedMessage '*docker buildx use*-DockerBuilder*-Architecture x86_64*'
        }
    }
}
