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
    Describe 'Publish-LambdaPSEcrImageIndex' -Tag 'Unit' {
        BeforeEach {
            Mock 'Get-ECRImageBatch' -MockWith {
                $manifest = "{`"digest`":`"$($ImageId.ImageDigest)`",`"note`":`"é`"}"
                [PSCustomObject]@{ Images = @([PSCustomObject]@{ ImageManifest = $manifest; ImageManifestMediaType = 'application/vnd.docker.distribution.manifest.v2+json' }) }
            }
            Mock 'Write-ECRImage' -MockWith { [PSCustomObject]@{ ImageId = [PSCustomObject]@{ ImageDigest = 'sha256:list' } } }
            $script:images = @(@{ Digest = 'sha256:x'; Architecture = 'x86_64' }, @{ Digest = 'sha256:a'; Architecture = 'arm64' })
        }

        It 'Should put a Docker manifest list of the images under the tag and return its digest' {
            # Act
            $digest = Publish-LambdaPSEcrImageIndex -RepositoryName rt -Tag v1 -Image $script:images -Region us-east-1

            # Assert
            $digest | Should -Be 'sha256:list'
            Should -Invoke 'Write-ECRImage' -Times 1 -Exactly -ParameterFilter {
                $list = $ImageManifest | ConvertFrom-Json
                $RepositoryName -eq 'rt' -and $ImageTag -eq 'v1' -and
                $ImageManifestMediaType -eq 'application/vnd.docker.distribution.manifest.list.v2+json' -and
                ($list.manifests.platform.architecture -join ',') -eq 'amd64,arm64' -and
                ($list.manifests.digest -join ',') -eq 'sha256:x,sha256:a' -and
                # The size is the manifest's UTF-8 byte count, not its character count.
                $list.manifests[0].size -eq [System.Text.Encoding]::UTF8.GetByteCount('{"digest":"sha256:x","note":"é"}')
            }
        }

        It 'Should read and put in the -RegistryId account when one is given' {
            # Act
            $null = Publish-LambdaPSEcrImageIndex -RepositoryName rt -Tag v1 -Image $script:images -RegistryId 444455556666 -Region us-east-1

            # Assert
            Should -Invoke 'Get-ECRImageBatch' -Times 2 -Exactly -ParameterFilter { $RegistryId -eq '444455556666' }
            Should -Invoke 'Write-ECRImage' -Times 1 -Exactly -ParameterFilter { $RegistryId -eq '444455556666' }
        }

        It 'Should throw OciImagePushFailed and put no list when an image is not in the repository' {
            # Arrange
            Mock 'Get-ECRImageBatch' -MockWith { [PSCustomObject]@{ Images = @() } }

            # Act / Assert
            { Publish-LambdaPSEcrImageIndex -RepositoryName rt -Tag v1 -Image $script:images -Region us-east-1 } |
                Should -Throw -ErrorId 'OciImagePushFailed,Publish-LambdaPSEcrImageIndex' -ExpectedMessage "*no image sha256:x*"
            Should -Not -Invoke 'Write-ECRImage'
        }
    }
}
