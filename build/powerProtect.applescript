-- ENABLE/DISABLE POWER PROTECT
on enableDisablePowerProtect(inputString)
    set helperPath to POSIX path of (path to home folder) & "Library/Application Support/AmphetamineGuard/amphetamine-guard"
    try
        if inputString is "enable" then
            do shell script quoted form of helperPath & " start"
        else if inputString is "disable" then
            do shell script quoted form of helperPath & " stop"
        end if
        return "success"
    on error
        -- Preserve sleep safety even if the local helper is unavailable.
        if inputString is "disable" then
            try
                do shell script "/usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0"
                return "success"
            end try
        end if
        return "fail"
    end try
end enableDisablePowerProtect

-- INSTALL THE CONFIGURATION FILE TO MAKE POWER PROTECT AUTHENTICATION-LESS
on installPowerProtectSudoOverride(inputString)
	
	try
		
		-- CREATE THE AUTHENTICATION OVERRIDE FILE AND THEN MOVE IT TO /etc/sudoers.d
		«event sysoexec» "touch ~/Library/Containers/com.if.Amphetamine/Data/Library/Application\\ Support/Amphetamine/amphetamine_PowerProtect; echo \"Cmnd_Alias PMSET_AMPHETAMINE= /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0" & linefeed & "%admin ALL=(ALL) NOPASSWD: PMSET_AMPHETAMINE\" >> ~/Library/Containers/com.if.Amphetamine/Data/Library/Application\\ Support/Amphetamine/amphetamine_PowerProtect; mv ~/Library/Containers/com.if.Amphetamine/Data/Library/Application\\ Support/Amphetamine/amphetamine_PowerProtect /etc/sudoers.d/amphetamine_PowerProtect || touch ~/Desktop/amphetamine_PowerProtect; echo \"Cmnd_Alias PMSET_AMPHETAMINE= /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0" & linefeed & "%admin ALL=(ALL) NOPASSWD: PMSET_AMPHETAMINE\" >> ~/Desktop/amphetamine_PowerProtect; mv ~/Desktop/amphetamine_PowerProtect /etc/sudoers.d/amphetamine_PowerProtect" with «class badm»
		
		return "success"
		
	on error
		
		return "fail"
		
	end try
	
end installPowerProtectSudoOverride


-- CHECK TO SEE IF THE POWER PROTECT AUTHENTICATION-LESS CONFIGURATION FILE EXISTS
on powerProtectSudoFileExists()
	
	tell application "System Events"
		
		if exists file "/etc/sudoers.d/amphetamine_PowerProtect" then
			
			return true
			
		else
			
			return false
			
		end if
		
	end tell
	
end powerProtectSudoFileExists
