$script:SystemTweaks = @(

    # =========================================================
    # ANTI-BLOATWARE
    # =========================================================
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t01')
        Category       = (Get-AIOString 'catalog.tweaks.cat.antibloat')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t01')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\CloudContent"
        RegistryKey    = "DisableWindowsConsumerFeatures"
        EnabledValue   = 1
        DefaultValue   = 0
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t02')
        Category       = (Get-AIOString 'catalog.tweaks.cat.antibloat')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t02')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\CloudContent"
        RegistryKey    = "DisableSoftLanding"
        EnabledValue   = 1
        DefaultValue   = 0
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t40')
        Category       = (Get-AIOString 'catalog.tweaks.cat.antibloat')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t40')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\OneDrive"
        RegistryKey    = "DisableFileSyncNGSC"
        EnabledValue   = 1
        DefaultValue   = "DeleteValue"
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t41')
        Category       = (Get-AIOString 'catalog.tweaks.cat.antibloat')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t41')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\CloudContent"
        PrimaryValue   = "DisableConsumerAccountStateContent"
        ExpectedData   = 1
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\CloudContent]
"DisableConsumerAccountStateContent"=dword:00000001

[HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows\CloudContent]
"DisableWindowsSpotlightFeatures"=dword:00000001
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\CloudContent]
"DisableConsumerAccountStateContent"=-

[HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows\CloudContent]
"DisableWindowsSpotlightFeatures"=-
"@
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t42')
        Category       = (Get-AIOString 'catalog.tweaks.cat.antibloat')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t42')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
        RegistryKey    = "ShowSyncProviderNotifications"
        EnabledValue   = 0
        DefaultValue   = 1
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t56')
        Category       = (Get-AIOString 'catalog.tweaks.cat.antibloat')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t56')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint"
        PrimaryValue   = "DisableImageCreator"
        ExpectedData   = 1
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint]
"DisableImageCreator"=dword:00000001
"DisableCocreator"=dword:00000001
"DisableGenerativeFill"=dword:00000001
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint]
"DisableImageCreator"=-
"DisableCocreator"=-
"DisableGenerativeFill"=-
"@
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t57')
        Category       = (Get-AIOString 'catalog.tweaks.cat.antibloat')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t57')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\WindowsNotepad"
        RegistryKey    = "DisableAIFeatures"
        EnabledValue   = 1
        DefaultValue   = "DeleteValue"
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t58')
        Category       = (Get-AIOString 'catalog.tweaks.cat.antibloat')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t58')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Edge"
        PrimaryValue   = "HubsSidebarEnabled"
        ExpectedData   = 0
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Edge]
"HubsSidebarEnabled"=dword:00000000
"CopilotPageContext"=dword:00000000
"EdgeShoppingAssistantEnabled"=dword:00000000
"ShowMicrosoftRewards"=dword:00000000
"PersonalizationReportingEnabled"=dword:00000000
"SpotlightExperiencesAndRecommendationsEnabled"=dword:00000000
"ShowRecommendationsEnabled"=dword:00000000
"NewTabPageHideDefaultTopSites"=dword:00000001
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Edge]
"HubsSidebarEnabled"=-
"CopilotPageContext"=-
"EdgeShoppingAssistantEnabled"=-
"ShowMicrosoftRewards"=-
"PersonalizationReportingEnabled"=-
"SpotlightExperiencesAndRecommendationsEnabled"=-
"ShowRecommendationsEnabled"=-
"NewTabPageHideDefaultTopSites"=-
"@
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t59')
        Category       = (Get-AIOString 'catalog.tweaks.cat.antibloat')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t59')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement"
        RegistryKey    = "ScoobeSystemSettingEnabled"
        EnabledValue   = 0
        DefaultValue   = 1
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t60')
        Category       = (Get-AIOString 'catalog.tweaks.cat.antibloat')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t60')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsBackup"
        PrimaryValue   = "DisableWindowsBackup"
        ExpectedData   = 1
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsBackup]
"DisableWindowsBackup"=dword:00000001

[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsBackup]
"DisableMonitoring"=dword:00000001
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsBackup]
"DisableWindowsBackup"=-

[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsBackup]
"DisableMonitoring"=-
"@
    },

    # =========================================================
    # RENDIMIENTO DEL SISTEMA (JUEGOS Y GENERAL)
    # =========================================================
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t03')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t03')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile"
        RegistryKey    = "SystemResponsiveness"
        EnabledValue   = 0
        DefaultValue   = 20
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t04')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t04')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games"
        RegistryKey    = "GPU Priority"
        EnabledValue   = 8
        DefaultValue   = 2
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t05')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t05')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games"
        RegistryKey    = "Priority"
        EnabledValue   = 6
        DefaultValue   = 2
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t06')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t06')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\GameDVR"
        PrimaryValue   = "AllowGameDVR"
        ExpectedData   = 0
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\GameDVR]
"AllowGameDVR"=dword:00000000

[HKEY_CURRENT_USER\System\GameConfigStore]
"GameDVR_Enabled"=dword:00000000

[HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\GameDVR]
"AppCaptureEnabled"=dword:00000000
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\GameDVR]
"AllowGameDVR"=-

[HKEY_CURRENT_USER\System\GameConfigStore]
"GameDVR_Enabled"=dword:00000001

[HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\GameDVR]
"AppCaptureEnabled"=dword:00000001
"@
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t07')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t07')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\GraphicsDrivers"
        RegistryKey    = "HwSchMode"
        EnabledValue   = 2
        DefaultValue   = 1
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t08')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t08')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\PriorityControl"
        RegistryKey    = "Win32PrioritySeparation"
        EnabledValue   = 26
        DefaultValue   = 2
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t09')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t09')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\FileSystem"
        RegistryKey    = "NtfsMemoryUsage"
        EnabledValue   = 2
        DefaultValue   = 0
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t10')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t10')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control"
        RegistryKey    = "WaitToKillServiceTimeout"
        EnabledValue   = "2000"
        DefaultValue   = "5000"
        RegistryType   = "String"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t11')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t11')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows Search"
        RegistryKey    = "EnableEnhancedSearchMode"
        EnabledValue   = 0
        DefaultValue   = 1
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t13')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t13')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\Session Manager\Power"
        RegistryKey    = "HibernateEnabled"
        EnabledValue   = 0
        DefaultValue   = 1
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t14')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t14')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity"
        PrimaryValue   = "Enabled"
        ExpectedData   = 0
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\DeviceGuard]
"EnableVirtualizationBasedSecurity"=dword:00000000

[HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity]
"Enabled"=dword:00000000
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\DeviceGuard]
"EnableVirtualizationBasedSecurity"=dword:00000001

[HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity]
"Enabled"=dword:00000001
"@
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t43')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t43')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Edge"
        PrimaryValue   = "StartupBoostEnabled"
        ExpectedData   = 0
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Edge]
"StartupBoostEnabled"=dword:00000000
"BackgroundModeEnabled"=dword:00000000
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Edge]
"StartupBoostEnabled"=-
"BackgroundModeEnabled"=-
"@
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t44')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t44')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\Session Manager\Power"
        RegistryKey    = "HiberbootEnabled"
        EnabledValue   = 0
        DefaultValue   = 1
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t45')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t45')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\ReserveManager"
        RegistryKey    = "ShippedWithReserves"
        EnabledValue   = 0
        DefaultValue   = 1
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t46')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t46')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling"
        RegistryKey    = "PowerThrottlingOff"
        EnabledValue   = 1
        DefaultValue   = "DeleteValue"
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t47')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t47')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\BitLocker"
        RegistryKey    = "PreventDeviceEncryption"
        EnabledValue   = 1
        DefaultValue   = "DeleteValue"
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t61')
        Category       = (Get-AIOString 'catalog.tweaks.cat.sysperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t61')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_CURRENT_USER\Software\Microsoft\DirectX\UserGpuPreferences"
        RegistryKey    = "DirectXUserGlobalSettings"
        EnabledValue   = "SwapEffectUpgradeEnable=1;"
        DefaultValue   = "DeleteValue"
        RegistryType   = "String"
    },

    # =========================================================
    # RENDIMIENTO UI E INTERFAZ
    # =========================================================
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t17')
        Category       = (Get-AIOString 'catalog.tweaks.cat.uiperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t17')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize"
        PrimaryValue   = "StartupDelayInMSec"
        ExpectedData   = 0
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize]
"StartupDelayInMSec"=dword:00000000
"WaitForIdleState"=dword:00000000
"@
        PayloadRestore = "DeleteKey"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t18')
        Category       = (Get-AIOString 'catalog.tweaks.cat.uiperf')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t18')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer"
        RegistryKey    = "MaxCachedIcons"
        EnabledValue   = "4096"
        DefaultValue   = "500"
        RegistryType   = "String"
    },

    # =========================================================
    # WINDOWS 11 UI
    # =========================================================
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t19')
        Category       = (Get-AIOString 'catalog.tweaks.cat.win11ui')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t19')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows\WindowsCopilot"
        PrimaryValue   = "TurnOffWindowsCopilot"
        ExpectedData   = 1
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot]
"TurnOffWindowsCopilot"=dword:00000001

[HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows\WindowsCopilot]
"TurnOffWindowsCopilot"=dword:00000001
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot]
"TurnOffWindowsCopilot"=-

[HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows\WindowsCopilot]
"TurnOffWindowsCopilot"=-
"@
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t20')
        Category       = (Get-AIOString 'catalog.tweaks.cat.win11ui')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t20')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\Windows Search"
        RegistryKey    = "EnableDynamicContentInWSB"
        EnabledValue   = 0
        DefaultValue   = "DeleteValue"
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t21')
        Category       = (Get-AIOString 'catalog.tweaks.cat.win11ui')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t21')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\Explorer"
        RegistryKey    = "HideTaskViewButton"
        EnabledValue   = 1
        DefaultValue   = 0
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t22')
        Category       = (Get-AIOString 'catalog.tweaks.cat.win11ui')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t22')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\System"
        RegistryKey    = "DisableAcrylicBackgroundOnLogon"
        EnabledValue   = 1
        DefaultValue   = 0
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t48')
        Category       = (Get-AIOString 'catalog.tweaks.cat.win11ui')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t48')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Dsh"
        RegistryKey    = "AllowNewsAndInterests"
        EnabledValue   = 0
        DefaultValue   = "DeleteValue"
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t49')
        Category       = (Get-AIOString 'catalog.tweaks.cat.win11ui')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t49')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\TaskbarDeveloperSettings"
        RegistryKey    = "TaskbarEndTask"
        EnabledValue   = 1
        DefaultValue   = 0
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t50')
        Category       = (Get-AIOString 'catalog.tweaks.cat.win11ui')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t50')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
        RegistryKey    = "TaskbarAl"
        EnabledValue   = 0
        DefaultValue   = 1
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t62')
        Category       = (Get-AIOString 'catalog.tweaks.cat.win11ui')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t62')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsAI"
        PrimaryValue   = "RemoveMicrosoftCopilotApp"
        ExpectedData   = 1
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsAI]
"RemoveMicrosoftCopilotApp"=dword:00000001

[HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows\WindowsAI]
"RemoveMicrosoftCopilotApp"=dword:00000001
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsAI]
"RemoveMicrosoftCopilotApp"=-

[HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows\WindowsAI]
"RemoveMicrosoftCopilotApp"=-
"@
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t63')
        Category       = (Get-AIOString 'catalog.tweaks.cat.win11ui')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t63')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
        PrimaryValue   = "Start_IrisRecommendations"
        ExpectedData   = 0
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced]
"Start_IrisRecommendations"=dword:00000000
"Start_AccountNotifications"=dword:00000000

[HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager]
"RotatingLockScreenOverlayEnabled"=dword:00000000
"SubscribedContent-338387Enabled"=dword:00000000
"SubscribedContent-338389Enabled"=dword:00000000
"SubscribedContent-310093Enabled"=dword:00000000
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced]
"Start_IrisRecommendations"=dword:00000001
"Start_AccountNotifications"=dword:00000001

[HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager]
"RotatingLockScreenOverlayEnabled"=dword:00000001
"SubscribedContent-338387Enabled"=dword:00000001
"SubscribedContent-338389Enabled"=dword:00000001
"SubscribedContent-310093Enabled"=dword:00000001
"@
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t64')
        Category       = (Get-AIOString 'catalog.tweaks.cat.win11ui')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t64')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer"
        RegistryKey    = "SettingsPageVisibility"
        EnabledValue   = "hide:home"
        DefaultValue   = "DeleteValue"
        RegistryType   = "String"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t65')
        Category       = (Get-AIOString 'catalog.tweaks.cat.win11ui')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t65')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_CURRENT_USER\Software\Classes\CLSID\{e88865ea-0e1c-4e20-9aa6-edcd0212c87c}"
        RegistryKey    = "System.IsPinnedToNameSpaceTree"
        EnabledValue   = 0
        DefaultValue   = 1
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t66')
        Category       = (Get-AIOString 'catalog.tweaks.cat.win11ui')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t66')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
        RegistryKey    = "UseCompactMode"
        EnabledValue   = 1
        DefaultValue   = 0
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t67')
        Category       = (Get-AIOString 'catalog.tweaks.cat.win11ui')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t67')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\Personalization"
        RegistryKey    = "NoLockScreen"
        EnabledValue   = 1
        DefaultValue   = "DeleteValue"
        RegistryType   = "DWord"
    },

    # =========================================================
    # PRIVACIDAD Y TELEMETRIA
    # =========================================================
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t23')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t23')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo"
        RegistryKey    = "Enabled"
        EnabledValue   = 0
        DefaultValue   = 1
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t24')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t24')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\DataCollection"
        RegistryKey    = "AllowTelemetry"
        EnabledValue   = 0
        DefaultValue   = 3
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t25')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t25')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsAI"
        RegistryKey    = "DisableAIDataAnalysis"
        EnabledValue   = 1
        DefaultValue   = 0
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t51')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t51')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsAI"
        PrimaryValue   = "DisableClickToDo"
        ExpectedData   = 1
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsAI]
"DisableClickToDo"=dword:00000001

[HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows\WindowsAI]
"DisableClickToDo"=dword:00000001
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsAI]
"DisableClickToDo"=-

[HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows\WindowsAI]
"DisableClickToDo"=-
"@
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t26')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t26')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\Windows Search"
        RegistryKey    = "AllowCortana"
        EnabledValue   = 0
        DefaultValue   = 1
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t27')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t27')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\Explorer"
        PrimaryValue   = "DisableSearchBoxSuggestions"
        ExpectedData   = 1
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\Explorer]
"DisableSearchBoxSuggestions"=dword:00000001

[HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows\Explorer]
"DisableSearchBoxSuggestions"=dword:00000001

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\Windows Search]
"DisableWebSearch"=dword:00000001
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\Explorer]
"DisableSearchBoxSuggestions"=-

[HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows\Explorer]
"DisableSearchBoxSuggestions"=-

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\Windows Search]
"DisableWebSearch"=-
"@
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t28')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t28')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy"
        RegistryKey    = "LetAppsRunInBackground"
        EnabledValue   = 2
        DefaultValue   = 0
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t29')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t29')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting"
        RegistryKey    = "Disabled"
        EnabledValue   = 1
        DefaultValue   = 0
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t30')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t30')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\EdgeUI"
        RegistryKey    = "DisableMFUTracking"
        EnabledValue   = 1
        DefaultValue   = 0
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t68')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t68')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsAI"
        RegistryKey    = "AllowRecallEnablement"
        EnabledValue   = 0
        DefaultValue   = "DeleteValue"
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t69')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t69')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsAI"
        RegistryKey    = "DisableSettingsAgent"
        EnabledValue   = 1
        DefaultValue   = "DeleteValue"
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t70')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t70')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\System"
        PrimaryValue   = "EnableActivityFeed"
        ExpectedData   = 0
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\System]
"EnableActivityFeed"=dword:00000000
"PublishUserActivities"=dword:00000000
"UploadUserActivities"=dword:00000000
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\System]
"EnableActivityFeed"=-
"PublishUserActivities"=-
"UploadUserActivities"=-
"@
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t71')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t71')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\DataCollection"
        PrimaryValue   = "DoNotShowFeedbackNotifications"
        ExpectedData   = 1
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\DataCollection]
"DoNotShowFeedbackNotifications"=dword:00000001

[HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows\CloudContent]
"DisableTailoredExperiencesWithDiagnosticData"=dword:00000001
"DisableWindowsSpotlightOnActionCenter"=dword:00000001
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\DataCollection]
"DoNotShowFeedbackNotifications"=-

[HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows\CloudContent]
"DisableTailoredExperiencesWithDiagnosticData"=-
"DisableWindowsSpotlightOnActionCenter"=-
"@
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t72')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t72')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\Windows Search"
        RegistryKey    = "AllowCloudSearch"
        EnabledValue   = 0
        DefaultValue   = "DeleteValue"
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t73')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t73')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\InputPersonalization"
        PrimaryValue   = "AllowInputPersonalization"
        ExpectedData   = 0
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\InputPersonalization]
"AllowInputPersonalization"=dword:00000000
"RestrictImplicitTextCollection"=dword:00000001
"RestrictImplicitInkingCollection"=dword:00000001
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\InputPersonalization]
"AllowInputPersonalization"=-
"RestrictImplicitTextCollection"=-
"RestrictImplicitInkingCollection"=-
"@
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t74')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t74')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\System"
        RegistryKey    = "AllowCrossDeviceClipboard"
        EnabledValue   = 0
        DefaultValue   = "DeleteValue"
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t75')
        Category       = (Get-AIOString 'catalog.tweaks.cat.privacy')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t75')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\FindMyDevice"
        RegistryKey    = "AllowFindMyDevice"
        EnabledValue   = 0
        DefaultValue   = "DeleteValue"
        RegistryType   = "DWord"
    },

    # =========================================================
    # RED / NETWORK
    # =========================================================
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t52')
        Category       = (Get-AIOString 'catalog.tweaks.cat.network')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t52')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization"
        RegistryKey    = "DODownloadMode"
        EnabledValue   = 0
        DefaultValue   = "DeleteValue"
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t34')
        Category       = (Get-AIOString 'catalog.tweaks.cat.network')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t34')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile"
        RegistryKey    = "NetworkThrottlingIndex"
        EnabledValue   = "4294967295"
        DefaultValue   = "10"
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t35')
        Category       = (Get-AIOString 'catalog.tweaks.cat.network')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t35')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Services\Ndu"
        RegistryKey    = "Start"
        EnabledValue   = 4
        DefaultValue   = 2
        RegistryType   = "DWord"
    },

    # =========================================================
    # EXTRAS / COMPORTAMIENTO
    # =========================================================
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t36')
        Category       = (Get-AIOString 'catalog.tweaks.cat.extras')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t36')
        Method         = "RegistryPayload"
        PrimaryPath    = "Registry::HKEY_CURRENT_USER\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32"
        PrimaryValue   = ""
        ExpectedData   = ""
        PayloadApply   = @"
Windows Registry Editor Version 5.00

[HKEY_CURRENT_USER\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32]
@=""
"@
        PayloadRestore = @"
Windows Registry Editor Version 5.00

[-HKEY_CURRENT_USER\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}]
"@
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t53')
        Category       = (Get-AIOString 'catalog.tweaks.cat.extras')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t53')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
        RegistryKey    = "HideFileExt"
        EnabledValue   = 0
        DefaultValue   = 1
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t54')
        Category       = (Get-AIOString 'catalog.tweaks.cat.extras')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t54')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
        RegistryKey    = "LaunchTo"
        EnabledValue   = 1
        DefaultValue   = 2
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t55')
        Category       = (Get-AIOString 'catalog.tweaks.cat.extras')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t55')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System"
        RegistryKey    = "VerboseStatus"
        EnabledValue   = 1
        DefaultValue   = 0
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t37')
        Category       = (Get-AIOString 'catalog.tweaks.cat.extras')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t37')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\CrashControl"
        RegistryKey    = "AutoReboot"
        EnabledValue   = 0
        DefaultValue   = 1
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t38')
        Category       = (Get-AIOString 'catalog.tweaks.cat.extras')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t38')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\FileSystem"
        RegistryKey    = "LongPathsEnabled"
        EnabledValue   = 1
        DefaultValue   = 0
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t39')
        Category       = (Get-AIOString 'catalog.tweaks.cat.extras')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t39')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\Explorer"
        RegistryKey    = "DisableNotificationCenter"
        EnabledValue   = 1
        DefaultValue   = 0
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t76')
        Category       = (Get-AIOString 'catalog.tweaks.cat.extras')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t76')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"
        RegistryKey    = "ExcludeWUDriversInQualityUpdate"
        EnabledValue   = 1
        DefaultValue   = "DeleteValue"
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t77')
        Category       = (Get-AIOString 'catalog.tweaks.cat.extras')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t77')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU"
        RegistryKey    = "NoAutoRebootWithLoggedOnUsers"
        EnabledValue   = 1
        DefaultValue   = "DeleteValue"
        RegistryType   = "DWord"
    },
    [PSCustomObject]@{
        Name           = (Get-AIOString 'catalog.tweaks.name.t78')
        Category       = (Get-AIOString 'catalog.tweaks.cat.extras')
        Description    = (Get-AIOString 'catalog.tweaks.desc.t78')
        Method         = "Registry"
        RegistryPath   = "Registry::HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
        RegistryKey    = "Hidden"
        EnabledValue   = 1
        DefaultValue   = 2
        RegistryType   = "DWord"
    }
)
