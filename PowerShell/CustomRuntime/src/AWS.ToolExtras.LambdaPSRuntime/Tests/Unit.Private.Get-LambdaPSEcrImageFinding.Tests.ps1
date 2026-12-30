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
    Describe 'Get-LambdaPSEcrImageFinding' -Tag 'Unit' {
        BeforeAll {
            # Writes a gzipped tar layer of the given entries: path -> bytes, or $null for a folder.
            $script:newLayer = {
                param([string]$Name, [System.Collections.IDictionary]$Entry)
                $path = [System.IO.Path]::Combine($TestDrive, "$Name.tar.gz")
                $file = [System.IO.File]::Create($path)
                $writer = [System.Formats.Tar.TarWriter]::new([System.IO.Compression.GZipStream]::new($file, [System.IO.Compression.CompressionLevel]::Fastest))
                foreach ($item in $Entry.GetEnumerator()) {
                    $tarEntry = [System.Formats.Tar.PaxTarEntry]::new([System.Formats.Tar.TarEntryType]::RegularFile, $item.Key)
                    $tarEntry.DataStream = [System.IO.MemoryStream]::new([byte[]]$item.Value)
                    $writer.WriteEntry($tarEntry)
                }
                $writer.Dispose()
                $path
            }
            # An ELF header whose e_machine (bytes 18-19) is x86-64 or AArch64.
            $script:elf = {
                param([int]$Machine)
                $bytes = [byte[]]::new(64)
                $bytes[0], $bytes[1], $bytes[2], $bytes[3], $bytes[18] = 0x7F, 0x45, 0x4C, 0x46, $Machine
                , $bytes
            }
            $script:text = , [byte[]][System.Text.Encoding]::UTF8.GetBytes('plain text, long enough to read a header from')
        }

        BeforeEach {
            Mock 'Open-LambdaPSLayerStream' -MockWith { [System.IO.File]::OpenRead($Url) }
        }

        It 'Should report <Case>' -ForEach @(
            @{ Case = 'nothing for a clean arm64 image, after a whiteout removes a lower layer''s /opt file'
               Layers = @([ordered]@{ 'var/runtime/bin/tool' = 0xB7; 'opt/leftover.md' = 'text' }, [ordered]@{ 'opt/.wh.leftover.md' = 'text' })
               Reserved = @(); Foreign = @() }
            @{ Case = 'a file left in /tmp'
               Layers = @([ordered]@{ 'tmp/cache.bin' = 'text' })
               Reserved = @('linux/arm64: /tmp/cache.bin'); Foreign = @() }
            @{ Case = 'nothing for x86-64 executables that a later layer deletes or replaces with an arm64 one'
               Layers = @([ordered]@{ 'var/runtime/bin/tool' = 0x3E; 'usr/local/bin/x' = 0x3E }, [ordered]@{ 'var/runtime/bin/.wh.tool' = 'text'; 'usr/local/bin/x' = 0xB7 })
               Reserved = @(); Foreign = @() }
            @{ Case = 'an x86-64 executable in an arm64 image'
               Layers = @([ordered]@{ 'var/runtime/bin/tool' = 0x3E })
               Reserved = @(); Foreign = @('linux/arm64: /var/runtime/bin/tool') }
        ) {
            # Arrange
            $layers = for ($i = 0; $i -lt $Layers.Count; $i++) {
                $entries = [ordered]@{}
                foreach ($item in $Layers[$i].GetEnumerator()) { $entries[$item.Key] = if ($item.Value -is [int]) { & $script:elf $item.Value } else { $script:text[0] } }
                @{ digest = & $script:newLayer "layer$i-$($Case.Length)" $entries }
            }
            $index = @{ manifests = @(@{ digest = 'sha256:arm'; platform = @{ os = 'linux'; architecture = 'arm64' } }) } | ConvertTo-Json -Depth 5
            $manifest = @{ layers = @($layers) } | ConvertTo-Json -Depth 5
            Mock 'Get-ECRImageBatch' -ParameterFilter { $ImageId.ImageTag -eq 'v1' } -MockWith { [PSCustomObject]@{ Images = @([PSCustomObject]@{ ImageManifest = $index }) } }.GetNewClosure()
            Mock 'Get-ECRImageBatch' -ParameterFilter { $ImageId.ImageDigest -eq 'sha256:arm' } -MockWith { [PSCustomObject]@{ Images = @([PSCustomObject]@{ ImageManifest = $manifest }) } }.GetNewClosure()
            Mock 'Get-ECRDownloadUrlForLayer' -MockWith { [PSCustomObject]@{ DownloadUrl = $LayerDigest } }

            # Act
            $findings = Get-LambdaPSEcrImageFinding -RepositoryName rt -ImageId @{ ImageTag = 'v1' } -Region us-east-1

            # Assert
            @($findings.ReservedPath) | Should -Be $Reserved
            @($findings.ForeignExecutable) | Should -Be $Foreign
            Should -Invoke 'Get-ECRDownloadUrlForLayer' -Times $Layers.Count -Exactly -ParameterFilter { $RepositoryName -eq 'rt' -and $Region -eq 'us-east-1' }
        }

        It 'Should throw ImageNotFound when ECR returns no image for the tag' {
            # Arrange
            Mock 'Get-ECRImageBatch' -MockWith { [PSCustomObject]@{ Images = @(); Failures = @([PSCustomObject]@{ FailureCode = 'ImageNotFound' }) } }

            # Act
            $act = { Get-LambdaPSEcrImageFinding -RepositoryName rt -ImageId @{ ImageTag = 'v1' } -Region us-east-1 }

            # Assert
            $act | Should -Throw -ErrorId 'ImageNotFound,Get-LambdaPSEcrImageFinding' -ExpectedMessage "*'rt' has no image v1*"
            Should -Invoke 'Get-ECRImageBatch' -Times 1 -Exactly
        }
    }
}
