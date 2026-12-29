# Run from a clean checkout before preparation adds the module link back to the root.
$ErrorActionPreference = 'Stop'
$checkout = (Get-Location).Path
$consumer = Join-Path ([IO.Path]::GetTempPath()) "bx effect consumer $([guid]::NewGuid())"
New-Item -ItemType Directory -Path $consumer | Out-Null
Copy-Item -LiteralPath "$PSScriptRoot/smoke.bxs", "$PSScriptRoot/boxlang.json" -Destination $consumer

function Invoke-ConsumerScript([string]$Script) {
    $output = & boxlang --bx-home .boxlang --bx-config boxlang.json $Script
    if ($LASTEXITCODE -ne 0) { throw "$Script failed$([Environment]::NewLine)$output" }
    return $output -join "`n"
}

Push-Location $consumer
try {
    box install "ID=$checkout" directory=boxlang_modules production=true save=false
    if ($LASTEXITCODE -ne 0) { throw 'Consumer installation failed' }

    $module = Join-Path $consumer 'boxlang_modules/bx-effect'
    $expected = @('box.json', 'ModuleConfig.bx', 'LICENSE', 'README.md', 'SKILL.md', 'CHANGELOG.md')
    $expected += Get-ChildItem -LiteralPath "$checkout/models" -Recurse -File -Filter '*.bx' |
        ForEach-Object { [IO.Path]::GetRelativePath($checkout, $_.FullName).Replace('\', '/') }
    $expected += Get-ChildItem -LiteralPath "$checkout/docs" -File -Filter '*.md' |
        ForEach-Object { "docs/$($_.Name)" }
    $actual = Get-ChildItem -LiteralPath $module -Recurse -Force -File |
        ForEach-Object { [IO.Path]::GetRelativePath($module, $_.FullName).Replace('\', '/') }
    $differences = Compare-Object $expected $actual -CaseSensitive
    if ($differences) { throw "Package contents differ (<= missing, => unexpected)`n$($differences | Out-String)" }

    $smoke = Invoke-ConsumerScript 'smoke.bxs'
    Write-Output $smoke
    if ($smoke -cnotmatch 'BX_EFFECT_CONSUMER_SMOKE_OK$') { throw 'Consumer smoke checks did not finish' }

    # Start a fresh CLI for each installed example so one block cannot supply another's imports or variables.
    $readme = (Get-Content -LiteralPath "$module/README.md" -Raw).Replace("`r`n", "`n")
    $examples = [regex]::Matches($readme, '(?ims)^[ \t]*```boxlang(?:[ \t]+[^\n]*)?\n(.*?)^[ \t]*```[ \t]*\n\s*^[ \t]*```text[ \t]*\n(.*?)\n[ \t]*```[ \t]*$')
    $count = [regex]::Matches($readme, '(?im)^[ \t]*```boxlang(?:[ \t]|$)').Count
    if (!$count -or $examples.Count -ne $count) { throw 'Each README boxlang fence needs a following text fence' }
    $index = 0
    foreach ($example in $examples) {
        $index++
        $file = "example$index.bxs"
        Set-Content -LiteralPath $file -Value $example.Groups[1].Value -NoNewline -Encoding utf8NoBOM
        $expectedOutput = $example.Groups[2].Value
        $output = Invoke-ConsumerScript $file
        if ($output -cne $expectedOutput) { throw "README example $index expected [$expectedOutput], received [$output]" }
    }
    Write-Output "Passed $index installed README examples."
} finally {
    Pop-Location
}
