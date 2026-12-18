@echo off
setlocal enabledelayedexpansion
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

echo 【屏幕不能当判据】lk2nd 在红米 2 上不会画出菜单、logo 或任何文字，
echo       进了 lk2nd 之后屏幕是绿的、白的、黑的、花的都正常。
echo       判断模式只看这一条：fastboot getvar max-fetch-size
echo         输出 max-fetch-size: 0x...（带值） = 已在 lk2nd 的 fastboot
echo         输出 getvar:max-fetch-size FAILED  = 还在原厂 fastboot
echo.
echo v2.3 流程：bootloader 已解锁，**同一个 fastboot 会话里三个分区一起刷**，
echo 不用再重启去按音量下进 lk2nd 的 fastboot（v2.2 就是卡在这一步）。
echo.

echo 【操作】手机关机，按住【音量下 + 电源】不放，插 USB 数据线，
echo         等电脑识别到设备后松手。
pause
call :wait_dev 60
if errorlevel 1 goto :err_nodev

set "_mode=原厂"
call :is_lk2nd
if not errorlevel 1 set "_mode=lk2nd"
echo.
echo 当前模式：!_mode! fastboot
echo.

if /i "!_mode!"=="lk2nd" goto :skip_boot

echo ==== 刷 boot（lk2nd 二级引导）====
fastboot flash boot lk2nd-msm8916.img
if errorlevel 1 (
    echo 普通 flash 失败，改用 flash:raw 重试...
    fastboot flash:raw boot lk2nd-msm8916.img
)
if errorlevel 1 (
    echo [错误] 刷 boot 失败。请确认：bootloader 已解锁、驱动已装、USB 线是数据线
    pause
    exit /b 1
)
goto :flash_system

:skip_boot
echo ==== 已在 lk2nd 的 fastboot：跳过 boot，只刷 system + userdata ====
echo （lk2nd 下 boot 分区被拆成 lk2nd[0~512K] + boot[512K 起]，
echo   在这里执行 flash boot 会写到 512K 偏移，把引导写坏）
echo.

:flash_system
echo ==== 刷 system（bootfs，64MB ext2，extlinux + 内核 + dtb）====
fastboot flash system bootfs.img
if errorlevel 1 (
    echo.
    echo [失败] 刷 system 被拒绝。常见原因：
    echo   1) bootloader 没解锁（这种情况连 boot 也刷不进去）；
    echo   2) 你进的是 lk2nd 的 fastboot，但它又不认 system —— 重启后只按【音量下】
    echo      进 lk2nd 再跑本脚本；详见包内 README 第十一章。
    pause
    exit /b 1
)

echo ==== 刷 userdata（rootfs，约 2GB）— 会清空用户数据 ====
fastboot flash userdata rootfs.img
if errorlevel 1 ( echo [错误] 刷 userdata 失败 & pause & exit /b 1 )

echo.
echo 重启进系统...
fastboot reboot

echo.
echo ============ 完成 ============
echo 首次开机要 1~3 分钟（会扩分区，屏幕黑着是正常的）
echo 如果超过 5 分钟屏幕仍不亮、也没法 SSH：不代表系统没起来 —— 红米 2 有 5 种屏，
echo 主线内核的面板驱动不覆盖全部。用 USB 串口(COMx, 115200, 免密) 或
echo ssh umeko@192.168.100.1 确认；排查见包内 README 第十一章。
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
exit /b 0

rem ============ 子过程 ============

:wait_dev
rem 等 fastboot 设备出现；%1 = 最多等多少秒
set "_tries=%~1"
set "_n=0"
:wait_dev_loop
fastboot devices 2>nul | findstr /i "fastboot" >nul
if not errorlevel 1 (
    echo   已连接：
    fastboot devices
    exit /b 0
)
set /a _n+=1
if !_n! GEQ !_tries! exit /b 1
timeout /t 1 /nobreak >nul
goto :wait_dev_loop

:is_lk2nd
rem lk2nd 才有的 max-fetch-size；必须匹配到带值的输出，
rem 因为原厂 fastboot 报 FAILED 时同样含 max-fetch-size 字样
fastboot getvar max-fetch-size 2>&1 | findstr /i /r /c:"max-fetch-size: 0x" /c:"max-fetch-size: [0-9]" >nul
exit /b %errorlevel%

:err_nodev
echo.
echo [错误] 没检测到 fastboot 设备。按顺序排查：
echo   1) USB 线必须是数据线（很多充电线只有供电）
echo   2) 换一个 USB 口，优先主板后的 USB 2.0 口，别用扩展坞
echo   3) 装 Google USB Driver 或 zadig（VID 18d1 PID D00D）
echo   4) 关机后按住【音量下 + 电源】不放，再插 USB
pause
exit /b 1
