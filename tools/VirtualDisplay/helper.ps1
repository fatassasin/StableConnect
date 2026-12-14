# 由计划任务“StableConnect 虚拟屏幕”以管理员身份运行。
# 只读 C:\VirtualDisplayDriver\request.txt 里的一个词：on / off / restart，结果写到 result.txt。
$conf = 'C:\VirtualDisplayDriver'
$req = (Get-Content (Join-Path $conf 'request.txt') -Raw -EA 0)
if ($req) { $req = $req.Trim().ToLowerInvariant() }
$out = Join-Path $conf 'result.txt'
# 记下每一步花了多久（有一次关屏要 38 秒，真正关驱动只要 0.7 秒，看看慢在哪）
$p0 = try { (Get-Process -Id $PID).StartTime } catch { Get-Date }
$startMs = [int]((Get-Date) - $p0).TotalMilliseconds
try {
  $dev = Get-PnpDevice -Class Display -EA Stop | ? { $_.HardwareID -contains 'Root\MttVDD' } | select -First 1
  if (!$dev) { throw '没装虚拟屏幕驱动' }
  $id = $dev.InstanceId
  $log = @("启动 $startMs ms，找设备到 $([int]((Get-Date) - $p0).TotalMilliseconds) ms")
  $t0 = Get-Date
  function Pnp([string]$verb) {
    $text = (pnputil $verb "$id" 2>&1 | Out-String).Trim() -replace '\s+', ' '
    $script:log += "pnputil $verb -> $LASTEXITCODE $text（$([int]((Get-Date) - $t0).TotalMilliseconds) ms）"
  }
  switch ($req) {
    { $_ -in 'on', 'restart' } {
      if ($dev.Status -eq 'OK') { Pnp '/restart-device' } else { Pnp '/enable-device' }
      # 开启要一点时间；还是"已禁用"的话换一种方式再开一次
      for ($i = 0; $i -lt 20 -and (Get-PnpDevice -InstanceId $id).Status -ne 'OK'; $i++) { Start-Sleep -Milliseconds 250 }
      if ((Get-PnpDevice -InstanceId $id).Status -ne 'OK') {
        try { Enable-PnpDevice -InstanceId $id -Confirm:$false -EA Stop; $log += 'Enable-PnpDevice ok' }
        catch { $log += "Enable-PnpDevice -> $($_.Exception.Message)" }
        for ($i = 0; $i -lt 20 -and (Get-PnpDevice -InstanceId $id).Status -ne 'OK'; $i++) { Start-Sleep -Milliseconds 250 }
      }
    }
    'off'     { Pnp '/disable-device' }
    default   { throw "不认识的请求：$req" }
  }
  $d = Get-PnpDevice -InstanceId $id
  $state = "$($d.Status) $($d.Problem)"
  if ($req -ne 'off' -and $d.Status -ne 'OK') {
    Set-Content $out "error $req 驱动开不起来（$state）$($log -join ' | ') $(Get-Date -Format o)" -Encoding UTF8
  } else {
    Set-Content $out "ok $req $state $($log -join ' | ') $(Get-Date -Format o)" -Encoding UTF8
  }
} catch {
  Set-Content $out "error $req $($_.Exception.Message) $(Get-Date -Format o)" -Encoding UTF8
}
