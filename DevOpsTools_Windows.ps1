Write-Host "Starting DevOps Installation Setup..." -ForegroundColor Cyan

$script:ExitCode = 0
$script:HadFailure = $false
$script:ChocolateyReady = $false
$script:WingetReady = $false
$script:Results = New-Object System.Collections.Generic.List[object]

function Add-Result {
    param(
        [string]$Tool,
        [string]$Action,
        [string]$Method,
        [string]$Status,
        [string]$Message
    )

    $script:Results.Add([PSCustomObject]@{
        Tool    = $Tool
        Action  = $Action
        Method  = $Method
        Status  = $Status
        Message = $Message
    }) | Out-Null
}

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-CommandAvailable {
    param([string]$CommandName)
    return [bool](Get-Command $CommandName -ErrorAction SilentlyContinue)
}

function Ensure-Chocolatey {
    if ($script:ChocolateyReady) {
        return
    }

    if (Test-CommandAvailable -CommandName "choco") {
        $env:Path += ";C:\ProgramData\chocolatey\bin"
        $script:ChocolateyReady = $true
        return
    }

    Write-Host "Chocolatey not found. Installing Chocolatey..."
    Set-ExecutionPolicy Bypass -Scope Process -Force
    [System.Net.ServicePointManager]::SecurityProtocol = 3072
    Invoke-Expression ((New-Object System.Net.WebClient).DownloadString('https://community.chocolatey.org/install.ps1'))

    $env:Path += ";C:\ProgramData\chocolatey\bin"
    if (-not (Test-CommandAvailable -CommandName "choco")) {
        throw "Chocolatey installation completed but 'choco' command is still unavailable."
    }

    $script:ChocolateyReady = $true
}

function Test-WingetPackageAvailable {
    param([string]$WingetId)

    if (-not $script:WingetReady) {
        return $false
    }

    & winget show --id $WingetId --exact --accept-source-agreements --disable-interactivity *> $null
    return ($LASTEXITCODE -eq 0)
}

function Invoke-WingetInstall {
    param([string]$WingetId)
    & winget install --id $WingetId --exact --silent --accept-package-agreements --accept-source-agreements --disable-interactivity
}

function Invoke-WingetUpgrade {
    param([string]$WingetId)
    & winget upgrade --id $WingetId --exact --silent --accept-package-agreements --accept-source-agreements --disable-interactivity
}

function Invoke-ChocoInstall {
    param([string]$ChocoId)
    & choco install $ChocoId -y --no-progress
}

function Invoke-ChocoUpgrade {
    param([string]$ChocoId)
    & choco upgrade $ChocoId -y --no-progress
}

function Install-OrUpdateTool {
    param(
        [string]$ToolName,
        [string]$WingetId,
        [string]$ChocoId,
        [string]$CommandName
    )

    $isInstalled = Test-CommandAvailable -CommandName $CommandName
    $action = if ($isInstalled) { "Update" } else { "Install" }

    try {
        $wingetPackageAvailable = Test-WingetPackageAvailable -WingetId $WingetId

        if ($wingetPackageAvailable) {
            if ($isInstalled) {
                $wingetOutput = Invoke-WingetUpgrade -WingetId $WingetId 2>&1 | Out-String
                if ($LASTEXITCODE -ne 0) {
                    throw "winget upgrade failed for '$WingetId'. $wingetOutput"
                }

                if ($wingetOutput -match "No applicable upgrade found|No newer package versions are available") {
                    Add-Result -Tool $ToolName -Action $action -Method "winget" -Status "UpToDate" -Message "Already on latest version."
                }
                else {
                    Add-Result -Tool $ToolName -Action $action -Method "winget" -Status "Updated" -Message "Updated successfully."
                }
            }
            else {
                $wingetOutput = Invoke-WingetInstall -WingetId $WingetId 2>&1 | Out-String
                if ($LASTEXITCODE -ne 0) {
                    throw "winget install failed for '$WingetId'. $wingetOutput"
                }
                Add-Result -Tool $ToolName -Action $action -Method "winget" -Status "Installed" -Message "Installed successfully."
            }

            return
        }

        Ensure-Chocolatey

        if ($isInstalled) {
            $chocoOutput = Invoke-ChocoUpgrade -ChocoId $ChocoId 2>&1 | Out-String
            if ($LASTEXITCODE -ne 0) {
                throw "choco upgrade failed for '$ChocoId'. $chocoOutput"
            }

            if ($chocoOutput -match "is the latest version available") {
                Add-Result -Tool $ToolName -Action $action -Method "choco" -Status "UpToDate" -Message "Already on latest version."
            }
            else {
                Add-Result -Tool $ToolName -Action $action -Method "choco" -Status "Updated" -Message "Updated successfully."
            }
        }
        else {
            $chocoOutput = Invoke-ChocoInstall -ChocoId $ChocoId 2>&1 | Out-String
            if ($LASTEXITCODE -ne 0) {
                throw "choco install failed for '$ChocoId'. $chocoOutput"
            }
            Add-Result -Tool $ToolName -Action $action -Method "choco" -Status "Installed" -Message "Installed successfully."
        }
    }
    catch {
        $script:HadFailure = $true
        Add-Result -Tool $ToolName -Action $action -Method "winget/choco" -Status "Failed" -Message $_.Exception.Message
    }
}

function Handle-WSL {
    try {
        if (-not (Test-CommandAvailable -CommandName "wsl")) {
            Write-Host "Enabling WSL optional features..."
            & dism.exe /online /enable-feature /featurename:Microsoft-Windows-Subsystem-Linux /all /norestart | Out-Null
            if ($LASTEXITCODE -ne 0) {
                throw "Failed enabling Microsoft-Windows-Subsystem-Linux feature."
            }

            & dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart | Out-Null
            if ($LASTEXITCODE -ne 0) {
                throw "Failed enabling VirtualMachinePlatform feature."
            }

            & wsl --set-default-version 2
            if ($LASTEXITCODE -ne 0) {
                throw "Failed setting WSL default version to 2."
            }

            & wsl --install -d Ubuntu
            if ($LASTEXITCODE -ne 0) {
                throw "Failed installing Ubuntu on WSL."
            }

            Add-Result -Tool "WSL" -Action "Install" -Method "native" -Status "Installed" -Message "WSL and Ubuntu setup initiated."
        }
        else {
            Add-Result -Tool "WSL" -Action "Check" -Method "native" -Status "Detected" -Message "WSL command already available."
        }

        & wsl --update
        if ($LASTEXITCODE -ne 0) {
            throw "wsl --update failed."
        }
        Add-Result -Tool "WSL" -Action "Update" -Method "native" -Status "Updated" -Message "wsl --update completed."
    }
    catch {
        $script:HadFailure = $true
        Add-Result -Tool "WSL" -Action "Install/Update" -Method "native" -Status "Failed" -Message $_.Exception.Message
    }
}

function Show-Summary {
    Write-Host ""
    Write-Host "================ INSTALLATION SUMMARY ================" -ForegroundColor Cyan

    if ($script:Results.Count -eq 0) {
        Write-Host "No actions were recorded." -ForegroundColor Yellow
    }
    else {
        $script:Results | Format-Table -AutoSize
    }

    $successful = $script:Results | Where-Object { $_.Status -in @("Installed", "Updated", "UpToDate", "Detected") } | Select-Object -ExpandProperty Tool -Unique
    $failed = $script:Results | Where-Object { $_.Status -eq "Failed" } | Select-Object -ExpandProperty Tool -Unique

    Write-Host ""
    Write-Host ("Successful/OK: " + ($(if ($successful) { $successful -join ", " } else { "None" }))) -ForegroundColor Green
    Write-Host ("Failed: " + ($(if ($failed) { $failed -join ", " } else { "None" }))) -ForegroundColor Red
    Write-Host "======================================================" -ForegroundColor Cyan
}

try {
    if (-not (Test-IsAdmin)) {
        throw "Please run PowerShell as Administrator."
    }

    $script:WingetReady = Test-CommandAvailable -CommandName "winget"

    if (-not $script:WingetReady) {
        Write-Host "winget is not available. Using Chocolatey fallback for package operations." -ForegroundColor Yellow
        Ensure-Chocolatey
    }

    $tools = @(
        @{ Name = "Git"; WingetId = "Git.Git"; ChocoId = "git"; Command = "git" },
        @{ Name = "VSCode"; WingetId = "Microsoft.VisualStudioCode"; ChocoId = "vscode"; Command = "code" },
        @{ Name = "AWS CLI"; WingetId = "Amazon.AWSCLI"; ChocoId = "awscli"; Command = "aws" },
        @{ Name = "Terraform"; WingetId = "HashiCorp.Terraform"; ChocoId = "terraform"; Command = "terraform" },
        @{ Name = "kubectl"; WingetId = "Kubernetes.kubectl"; ChocoId = "kubernetes-cli"; Command = "kubectl" },
        @{ Name = "VirtualBox"; WingetId = "Oracle.VirtualBox"; ChocoId = "virtualbox"; Command = "VBoxManage" },
        @{ Name = "Docker Desktop"; WingetId = "Docker.DockerDesktop"; ChocoId = "docker-desktop"; Command = "docker" },
        @{ Name = "ArgoCD"; WingetId = "argoproj.argocd"; ChocoId = "argocd-cli"; Command = "argocd" }
    )

    foreach ($tool in $tools) {
        Install-OrUpdateTool -ToolName $tool.Name -WingetId $tool.WingetId -ChocoId $tool.ChocoId -CommandName $tool.Command
    }

    Handle-WSL

    if ($script:HadFailure) {
        $script:ExitCode = 1
    }
}
catch {
    $script:HadFailure = $true
    $script:ExitCode = 1
    Add-Result -Tool "Script" -Action "Execution" -Method "runtime" -Status "Failed" -Message $_.Exception.Message
}
finally {
    Show-Summary

    if ($script:ExitCode -eq 0) {
        Write-Host "DevOps setup completed successfully." -ForegroundColor Green
    }
    else {
        Write-Host "DevOps setup completed with failures." -ForegroundColor Red
    }

    exit $script:ExitCode
}
