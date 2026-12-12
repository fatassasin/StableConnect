# 由计划任务“StableConnect 虚拟屏幕”以管理员身份运行。
# 只读 C:\VirtualDisplayDriver\request.txt 里的一个词：on / off / restart，结果写到 result.txt。
$conf = 'C:\VirtualDisplayDriver'
$req = (Get-Content (Join-Path $conf 'request.txt') -Raw -EA 0)
if ($req) { $req = $req.Trim().ToLowerInvariant() }
$out = Join-Path $conf 'result.txt'
try {
  $dev = Get-PnpDevice -Class Display -EA Stop | ? { $_.HardwareID -contains 'Root\MttVDD' } | select -First 1
  if (!$dev) { throw '没装虚拟屏幕驱动' }
  $id = $dev.InstanceId
  switch ($req) {
    'on'      { if ($dev.Status -eq 'OK') { pnputil /restart-device "$id" | Out-Null } else { pnputil /enable-device "$id" | Out-Null } }
    'restart' { if ($dev.Status -eq 'OK') { pnputil /restart-device "$id" | Out-Null } else { pnputil /enable-device "$id" | Out-Null } }
    'off'     { pnputil /disable-device "$id" | Out-Null }
    default   { throw "不认识的请求：$req" }
  }
  $now = (Get-PnpDevice -InstanceId $id).Status
  Set-Content $out "ok $req $now $(Get-Date -Format o)" -Encoding UTF8
} catch {
  Set-Content $out "error $req $($_.Exception.Message) $(Get-Date -Format o)" -Encoding UTF8
}
