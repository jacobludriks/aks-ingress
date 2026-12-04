<#
.SYNOPSIS
Writes summary.json and summary.md from the raw results of a load-test.ps1 run. Needs no Azure.

.DESCRIPTION
Latency is that of successful requests, from asking for a connection to the last byte; error rates
are beside it. At each fixed rate the figures are the medians of the runs. A run's maximum sustained
rate is the highest rate, fixed or on the ramp, whose step stayed within the run's limits. The
limiting component is inferred from the first step above it, from the CPU of the load generator and
of the cluster during that step; it is a pointer to check, not a measurement.

.PARAMETER Directory
The directory of the run: run.json and one pattern-<n> folder per ingress pattern.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Directory
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

# Percent of the CPU available at which the load generator, a container or a node counts as the limit.
$busy = 85
$payloadBytes = @{ '1kb' = 1024; '100kb' = 102400 }

$Directory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Directory)
$run = Get-Content -Raw -LiteralPath (Join-Path $Directory 'run.json') | ConvertFrom-Json

# A property that may be absent.
function Get-Property($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($property) { return $property.Value }
    return $null
}

function Get-Median($Values) {
    $sorted = @($Values | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ } | Sort-Object)
    if ($sorted.Count -eq 0) { return $null }
    $middle = [int][Math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2) { return $sorted[$middle] }
    return ($sorted[$middle - 1] + $sorted[$middle]) / 2
}

function Get-Rounded($Value, [int]$Digits = 1) {
    if ($null -eq $Value) { return $null }
    return [Math]::Round([double]$Value, $Digits)
}

# Kubernetes writes CPU as cores ('2', '1.5') or millicores ('500m').
function ConvertTo-Millicores([string]$Cpu) {
    if ($Cpu.EndsWith('m')) { return [double]$Cpu.TrimEnd('m') }
    return 1000 * [double]$Cpu
}

# One line of steps.tsv with what k6 reported for it.
function Read-Step($Line, [string]$PatternDirectory) {
    $file = Join-Path $PatternDirectory "k6\$($Line.id).json"
    $metrics = $null
    if (Test-Path -LiteralPath $file) { $metrics = (Get-Content -Raw -LiteralPath $file | ConvertFrom-Json).metrics }
    function Value($Metric, $Name) { return (Get-Property (Get-Property (Get-Property $metrics $Metric) 'values') $Name) }

    $succeeded = [double](Value 'succeeded' 'count')
    $step = [ordered]@{
        id = $Line.id; phase = $Line.phase; run = [int]$Line.run; payload = $Line.payload; connection = $Line.connection
        rate = [int]$Line.rate; seconds = [int]$Line.seconds; start = [long]$Line.start; end = [long]$Line.end
        sustained = ($Line.exit -eq '0'); loadGeneratorCpu = [int]$Line.cpu
        succeeded = $succeeded; achievedRate = Get-Rounded ($succeeded / [int]$Line.seconds)
        errorRate = Get-Rounded (Value 'errors' 'rate') 5
        dropped = [double](Value 'dropped_iterations' 'count')
        p50 = $null; p95 = $null; p99 = $null; handshakeP50 = $null; handshakeP95 = $null; handshakeP99 = $null
    }
    # Without a successful request there is no latency, whatever zeros k6 may report.
    if ($succeeded -gt 0) {
        $step.p50 = Get-Rounded (Value 'latency' 'p(50)') 2
        $step.p95 = Get-Rounded (Value 'latency' 'p(95)') 2
        $step.p99 = Get-Rounded (Value 'latency' 'p(99)') 2
        $step.handshakeP50 = Get-Rounded (Value 'tls_handshake' 'p(50)') 2
        $step.handshakeP95 = Get-Rounded (Value 'tls_handshake' 'p(95)') 2
        $step.handshakeP99 = Get-Rounded (Value 'tls_handshake' 'p(99)') 2
    }
    return (New-Object psobject -Property $step)
}

function Read-Samples([string]$PatternDirectory) {
    $file = Join-Path $PatternDirectory 'cluster-samples.tsv'
    if (-not (Test-Path -LiteralPath $file)) { return @() }
    return @(Get-Content -LiteralPath $file | Where-Object { $_ } | ForEach-Object {
        $epoch, $kind, $name, $value = $_ -split "`t"
        New-Object psobject -Property @{ Epoch = [long]$epoch; Kind = $kind; Name = $name; Value = [double]$value }
    })
}

# What held a step back, as far as CPU tells.
function Get-LimitingComponent($Step, $Samples, [hashtable]$Limits) {
    $generator = "load generator CPU $($Step.loadGeneratorCpu)%"
    if ($Step.loadGeneratorCpu -ge $busy) {
        return @{ Component = 'load generator CPU (the pattern may sustain more)'; Evidence = $generator }
    }
    # Metrics lag behind by some seconds.
    $during = @($Samples | Where-Object { $_.Epoch -ge $Step.start + 20 -and $_.Epoch -le $Step.end + 20 })
    if ($during.Count -eq 0) {
        return @{ Component = 'not determined: no cluster sample during the failing step'; Evidence = $generator }
    }
    $containers = @($during | Where-Object { $_.Kind -eq 'container' } | Sort-Object Value -Descending)
    foreach ($sample in $containers) {
        if ($Limits.ContainsKey($sample.Name) -and 100 * $sample.Value / $Limits[$sample.Name] -ge $busy) {
            $parts = $sample.Name -split '/'
            return @{ Component = "CPU limit of container $($parts[2]) in $($parts[0])"; Evidence = "$($sample.Name) $($sample.Value)m of $($Limits[$sample.Name])m; $generator" }
        }
    }
    $node = @($during | Where-Object { $_.Kind -eq 'node' } | Sort-Object Value -Descending)
    $evidence = $generator
    if ($node.Count -gt 0) { $evidence += "; busiest node $($node[0].Value)%" }
    if ($containers.Count -gt 0) { $evidence += "; busiest container $($containers[0].Name) $($containers[0].Value)m" }
    if ($node.Count -gt 0 -and $node[0].Value -ge $busy) { return @{ Component = 'cluster node CPU'; Evidence = $evidence } }
    return @{ Component = 'origin gateway or network, by elimination'; Evidence = $evidence }
}

function Get-SteadyFigures($Steps) {
    $groups = @($Steps | Where-Object { $_.phase -eq 'steady' } | Group-Object payload, connection, rate)
    return @($groups | ForEach-Object {
        $of = @($_.Group)
        New-Object psobject -Property ([ordered]@{
            payload = $of[0].payload; connection = $of[0].connection; rate = $of[0].rate; runs = $of.Count
            sustainedRuns = @($of | Where-Object { $_.sustained }).Count
            achievedRate = Get-Rounded (Get-Median ($of | ForEach-Object { $_.achievedRate }))
            errorRate = Get-Rounded (Get-Median ($of | ForEach-Object { $_.errorRate })) 5
            p50 = Get-Rounded (Get-Median ($of | ForEach-Object { $_.p50 })) 2
            p95 = Get-Rounded (Get-Median ($of | ForEach-Object { $_.p95 })) 2
            p99 = Get-Rounded (Get-Median ($of | ForEach-Object { $_.p99 })) 2
            handshakeP50 = Get-Rounded (Get-Median ($of | ForEach-Object { $_.handshakeP50 })) 2
            handshakeP95 = Get-Rounded (Get-Median ($of | ForEach-Object { $_.handshakeP95 })) 2
            handshakeP99 = Get-Rounded (Get-Median ($of | ForEach-Object { $_.handshakeP99 })) 2
        })
    })
}

function Get-SaturationFigures($Steps, $Samples, [hashtable]$Limits) {
    $groups = @($Steps | Where-Object { $_.phase -eq 'steady' -or $_.phase -eq 'ramp' } | Group-Object payload, connection)
    return @($groups | ForEach-Object {
        $first = $_.Group[0]
        $perRun = @($_.Group | Group-Object run | ForEach-Object {
            $sustained = @($_.Group | Where-Object { $_.sustained } | Sort-Object rate)
            $maximum = 0
            if ($sustained.Count -gt 0) { $maximum = $sustained[-1].rate }
            $failed = @($_.Group | Where-Object { -not $_.sustained -and $_.rate -gt $maximum } | Sort-Object rate)
            $result = [ordered]@{
                run = $_.Group[0].run; maxSustainedRate = $maximum; firstFailedRate = $null
                errorRateThere = $null; p99There = $null; achievedRateThere = $null
                limitingComponent = "none reached: no step above $maximum/s failed"; evidence = ''
            }
            if ($failed.Count -gt 0) {
                $step = $failed[0]
                $limit = Get-LimitingComponent $step $Samples $Limits
                $result.firstFailedRate = $step.rate
                $result.errorRateThere = $step.errorRate
                $result.p99There = $step.p99
                $result.achievedRateThere = $step.achievedRate
                $result.limitingComponent = $limit.Component
                $result.evidence = $limit.Evidence
            }
            New-Object psobject -Property $result
        })
        $maximum = Get-Median ($perRun | ForEach-Object { $_.maxSustainedRate })
        $common = @($perRun | Group-Object limitingComponent | Sort-Object Count -Descending)[0]
        New-Object psobject -Property ([ordered]@{
            payload = $first.payload; connection = $first.connection; maxSustainedRate = $maximum
            megabitsPerSecond = Get-Rounded ($maximum * $payloadBytes[$first.payload] * 8 / 1000000)
            limitingComponent = $common.Group[0].limitingComponent; runsAgreeing = "$($common.Count) of $($perRun.Count)"
            runs = $perRun
        })
    })
}

function Format-Cell($Value) {
    if ($null -eq $Value) { return '-' }
    return [string]$Value
}

function ConvertTo-MarkdownTable([string[]]$Headers, $Rows) {
    $lines = @("| $($Headers -join ' | ') |", "|$(' --- |' * $Headers.Count)")
    foreach ($row in $Rows) { $lines += "| $((@($row) | ForEach-Object { Format-Cell $_ }) -join ' | ') |" }
    return $lines
}

function Format-Percent($Rate) {
    if ($null -eq $Rate) { return '-' }
    return "$([Math]::Round(100 * $Rate, 3))%"
}

$summary = [ordered]@{
    startedAt = $run.startedAt; mode = $run.mode; commit = $run.commit; region = $run.region
    profile = $run.profile; loadGenerator = $run.loadGenerator; cluster = $run.cluster; patterns = [ordered]@{}
}
$limits = $run.profile.sustainedWithin
$markdown = @(
    "# Load test, $($run.mode), $($run.startedAt)"
    ''
    "Commit $($run.commit), $($run.region). Load generator $($run.loadGenerator.vmSize) with k6 $($run.loadGenerator.k6), $($run.profile.protocol)."
    "Cluster: Kubernetes $($run.cluster.kubernetes), $($run.cluster.istioRevision), nodes $(($run.cluster.nodePools | ForEach-Object { "$($_.count) x $($_.vmSize)" }) -join ', ')."
    'Latency is of successful requests, in milliseconds, including the wait for a connection and its setup.'
)
if ($run.mode -eq 'full') {
    $markdown += "Medians of $($run.profile.runs) runs of $($run.profile.steadySeconds) s per rate. A step is sustained with at most $(Format-Percent $limits.MaxErrorRate) errors, at least $(Format-Percent $limits.MinAchieved) of the rate and p99 up to $($limits.MaxP99Milliseconds) ms."
}

foreach ($entry in $run.patterns.PSObject.Properties) {
    $number = $entry.Name
    $pattern = $entry.Value
    $patternDirectory = Join-Path $Directory "pattern-$number"
    $stepsFile = Join-Path $patternDirectory 'steps.tsv'
    $steps = @()
    if (Test-Path -LiteralPath $stepsFile) {
        $steps = @(Import-Csv -LiteralPath $stepsFile -Delimiter "`t" | ForEach-Object { Read-Step $_ $patternDirectory })
    }
    $containerLimits = @{}
    foreach ($pod in @($pattern.pods)) {
        foreach ($container in @($pod.containers)) {
            $cpu = Get-Property (Get-Property $container.resources 'limits') 'cpu'
            if ($cpu) { $containerLimits["$($pod.namespace)/$($pod.name)/$($container.name)"] = ConvertTo-Millicores $cpu }
        }
    }
    $status = Get-Property $pattern 'status'
    if (-not $status) { $status = 'did not finish' }
    $smoke = @($steps | Where-Object { $_.phase -eq 'smoke' })
    $steady = @(Get-SteadyFigures $steps)
    $saturation = @(Get-SaturationFigures $steps (Read-Samples $patternDirectory) $containerLimits)
    $summary.patterns[$number] = [ordered]@{
        name = $pattern.name; status = $status; originCapacity = $pattern.originCapacity
        deployments = $pattern.deployments; pods = $pattern.pods
        smoke = $smoke; steady = $steady; saturation = $saturation
    }

    $capacity = @($pattern.originCapacity.PSObject.Properties | ForEach-Object { "$($_.Name): $($_.Value)" }) -join '; '
    $replicas = @($pattern.deployments | ForEach-Object { "$($_.namespace)/$($_.name) x $($_.replicas)" }) -join ', '
    $markdown += @('', "## Pattern $($number): $($pattern.name)", '', "Status: $status", '', "Capacity: $capacity. Replicas: $replicas. Container resources are in summary.json.")
    if ($smoke.Count -gt 0) {
        $markdown += @('', '### Smoke', '')
        $markdown += ConvertTo-MarkdownTable 'Payload', 'Connections', 'Rate/s', 'Succeeded', 'Error rate', 'p50', 'p99', 'Passed' @(
            $smoke | ForEach-Object { , @($_.payload, $_.connection, $_.rate, $_.succeeded, (Format-Percent $_.errorRate), $_.p50, $_.p99, $(if ($_.sustained) { 'yes' } else { 'NO' })) })
    }
    if ($steady.Count -gt 0) {
        $markdown += @('', '### Latency at fixed rates', '')
        $markdown += ConvertTo-MarkdownTable 'Payload', 'Connections', 'Rate/s', 'Achieved/s', 'Error rate', 'p50', 'p95', 'p99', 'TLS handshake p50', 'Sustained in' @(
            $steady | ForEach-Object { , @($_.payload, $_.connection, $_.rate, $_.achievedRate, (Format-Percent $_.errorRate), $_.p50, $_.p95, $_.p99, $_.handshakeP50, "$($_.sustainedRuns) of $($_.runs) runs") })
    }
    if ($saturation.Count -gt 0) {
        $markdown += @('', '### Saturation', '')
        $markdown += ConvertTo-MarkdownTable 'Payload', 'Connections', 'Max sustained/s', 'Mbit/s of payload', 'Limiting component (inferred)', 'Runs agreeing' @(
            $saturation | ForEach-Object { , @($_.payload, $_.connection, $_.maxSustainedRate, $_.megabitsPerSecond, $_.limitingComponent, $_.runsAgreeing) })
        $markdown += ''
        foreach ($group in $saturation) {
            foreach ($result in $group.runs) {
                if ($null -eq $result.firstFailedRate) { continue }
                $markdown += "- $($group.payload), $($group.connection), run $($result.run): $($result.firstFailedRate)/s not sustained (achieved $($result.achievedRateThere)/s, errors $(Format-Percent $result.errorRateThere), p99 $(Format-Cell $result.p99There) ms); $($result.evidence)"
            }
        }
    }
}

$encoding = New-Object Text.UTF8Encoding $false
[IO.File]::WriteAllText((Join-Path $Directory 'summary.json'), ($summary | ConvertTo-Json -Depth 12), $encoding)
[IO.File]::WriteAllText((Join-Path $Directory 'summary.md'), (($markdown -join "`n") + "`n"), $encoding)
Write-Host ($markdown -join "`n")
Write-Host "`nWritten: $(Join-Path $Directory 'summary.md') and summary.json"
