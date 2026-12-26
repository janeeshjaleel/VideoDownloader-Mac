-- Uninstall Video Downloader, by Janeesh Jaleel. Runs uninstall.sh from inside this app.
set uninstallCmd to quoted form of (POSIX path of (path to me) & "Contents/Resources/uninstall.sh") & " " & quoted form of (POSIX path of (path to home folder))
display dialog "This removes Video Downloader and its setup files from this Mac. They go to the Trash, so you can put them back. Videos in your Downloads folder are kept." buttons {"Cancel", "Uninstall"} default button "Cancel" cancel button "Cancel" with title "Uninstall Video Downloader" with icon caution
try
	set out to do shell script "/bin/bash " & uninstallCmd
	display dialog "Video Downloader was removed." & return & return & out buttons {"OK"} default button "OK" with title "Uninstall Video Downloader"
on error errMsg number errNum
	if errNum is 2 or errMsg contains "needs admin" then
		try
			set out to do shell script "/bin/bash " & uninstallCmd with administrator privileges
			display dialog "Video Downloader was removed." & return & return & out buttons {"OK"} default button "OK" with title "Uninstall Video Downloader"
		on error e2
			display dialog "Video Downloader couldn't be removed: " & e2 buttons {"OK"} default button "OK" with icon stop
		end try
	else if errNum is not -128 then
		display dialog "Video Downloader couldn't be removed: " & errMsg buttons {"OK"} default button "OK" with icon stop
	end if
end try
