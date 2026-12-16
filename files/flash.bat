@echo off
setlocal
cd /d "%~dp0"

echo ============================================================
echo  红米 2 (wt88047) 刷 umeko Ubuntu 24.04
echo  已预置：限充(4.00V/80%%停充/45C保护)、低内存优化、WiFi固件
echo ============================================================
echo.
echo 分区布局：boot=lk2nd   system=bootfs   userdata=rootfs
echo.

where fastboot >nul 2>nul
if errorlevel 1 (
    echo [错误] 找不到 fastboot.exe
    echo 请下载 platform-tools 并把本目录放进同一文件夹，或把它加到 PATH：
    echo   https://developer.android.com/tools/releases/platform-tools
    pause
    exit /b 1
)

if not exist "lk2nd-msm8916.img" ( echo [错误] 缺 lk2nd-msm8916.img & pause & exit /b 1 )
if not exist "bootfs.img"        ( echo [错误] 缺 bootfs.img & pause & exit /b 1 )
if not exist "rootfs.img"        ( echo [错误] 缺 rootfs.img & pause & exit /b 1 )

echo ============ 第 1 阶段：原厂 fastboot 刷 lk2nd ============
echo 【操作】手机关机，按住【音量下 + 电源】直到出现 fastboot 画面，插 USB
echo.
pause
fastboot devices
echo.
echo 正在刷 lk2nd 到 boot 分区...
fastboot flash boot lk2nd-msm8916.img
if errorlevel 1 (
    echo 普通 flash 失败，改用 flash:raw 重试...
    fastboot flash:raw boot lk2nd-msm8916.img
)
if errorlevel 1 (
    echo [错误] 刷 lk2nd 失败。请确认：驱动已装、USB 线是数据线、真的在 fastboot 模式
    pause
    exit /b 1
)

echo.
echo lk2nd 已刷入。现在重启手机。
fastboot reboot
echo.
echo ============ 第 2 阶段：lk2nd fastboot 刷 system+userdata ============
echo 【操作】手机重启出现 lk2nd 画面后，按住【音量下 + 电源】进入 lk2nd 的 fastboot
echo         等几秒让 USB 重新枚举
echo.
pause
fastboot devices
echo.

echo 正在刷 bootfs 到 system 分区...
fastboot flash system bootfs.img
if errorlevel 1 ( echo [错误] 刷 system 失败 & pause & exit /b 1 )

echo 正在刷 rootfs 到 userdata（会清空用户数据）...
fastboot flash userdata rootfs.img
if errorlevel 1 ( echo [错误] 刷 userdata 失败 & pause & exit /b 1 )

echo 重启进系统...
fastboot reboot

echo.
echo ============ 完成 ============
echo 首次开机要 1~3 分钟（会扩分区，屏幕黑着是正常的）
echo.
echo 登录：USB串口(ttyGS0/COMx, 115200, 免密) 或 ssh umeko@192.168.100.1
echo       默认账号 umeko / 1234，登录后第一件事：passwd
echo.
echo 登录后跑这一条，把初始化全做完（幂等，可重复跑）：
echo     redmi2-setup              ^(交互式^)
echo     sudo redmi2-setup --yes   ^(非交互全自动^)
echo     redmi2-setup check        ^(只看状态不改^)
echo.
echo 它会依次做：改密码提示 -^> WiFi -^> 关 WiFi 省电 -^> 国内 NTP -^>
echo             低内存优化 -^> 装 Docker -^> 限充验证 -^> 健康巡检
echo.
echo 想手动逐项做（等价命令）：
echo   1) passwd                          改密码
echo   2) sudo nmtui                      配 WiFi
echo   3) sudo redmi2-net fix-wifi        关 WiFi 省电
echo   4) sudo redmi2-net ntp             配国内时间源
echo   5) sudo redmi2-optimize apply      应用优化
echo   6) sudo MUDA=1 bash /usr/local/sbin/redmi2-install-docker
echo   7) sudo redmi2-charge-limit check  确认限充生效
echo.
echo 速查：redmi2-help
pause
