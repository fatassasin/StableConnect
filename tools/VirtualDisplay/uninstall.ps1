# 卸载虚拟屏幕驱动（管理员身份运行）
Get-PnpDevice -Class Display -EA 0 | ? { $_.HardwareID -contains 'Root\MttVDD' } | % { pnputil /remove-device $_.InstanceId }
pnputil /enum-drivers | Select-String -Context 1,0 'mttvdd.inf' | % { ($_.Context.PreContext[0] -split ':')[1].Trim() } | % { pnputil /delete-driver $_ /uninstall /force }
Unregister-ScheduledTask -TaskName 'StableConnect 虚拟屏幕' -Confirm:$false -EA 0
"已卸载。C:\VirtualDisplayDriver 文件夹和受信任的发布者里的证书可以手动删除。"
