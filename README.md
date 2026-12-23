<div align="center">

  # `Minecraft Startup Script`
![GitHub Release](https://img.shields.io/github/v/release/GarnServo/mc-startup-script?style=for-the-badge&logo=github&labelColor=1a1a1a&color=EB5B27) &nbsp; ![GitHub Downloads (all assets, all releases)](https://img.shields.io/github/downloads/GarnServo/mc-startup-script/total?style=for-the-badge&logo=GitHub&labelColor=1a1a1a&color=EB5B27)


### A lightweight Windows launcher for Minecraft servers, with guided setup, automatic Java selection, crash recovery, Discord status updates, and safe self-updates.

</div>

## Features
1️⃣ Guided setup, from an empty folder to a running server  
2️⃣ Downloads Paper, Fabric, NeoForge or vanilla for you, or uses the server you already have  
3️⃣ Finds a suitable Java, or downloads one just for this server  
4️⃣ Menu for settings, server updates, backups and help for friends joining  
5️⃣ Toggleable auto-restart with crash loop protection  
6️⃣ Customisable or calculated JVM flags (+ RAM allocation + GUI)  
7️⃣ Discord webhook integration  
8️⃣ Auto-updates with latest version from GitHub  
## Requirements
- Windows OS
- Windows PowerShell 5.1
- An internet connection for setup and downloads

Java is found automatically, or downloaded if none of your installed versions fit.
## How to Use
1. Download the script's [latest `START.BAT` release](https://github.com/GarnServo/mc-startup-script/releases/latest) (ensure it is saved as a '.bat').
2. Place it in your Minecraft server's folder, or in a new empty folder.
3. Double click the file, or run it from a terminal.
4. On first use, the script downloads `core.ps1` and takes you through setup.

After setup, starting the script launches the server. Press any key during the short countdown to open the menu instead, where you can change settings, update the server, back it up or see how friends can join. The same menu opens when the server stops, unless auto-restart is on.

With auto-restart on, press any key during the restart countdown to stop it from restarting.

Settings are stored in `config/StartupScript.json`. You can also edit that file directly for custom JVM flags or webhook text.
Older v1 installations using `config/StartupScript.conf` are imported automatically when v2 starts. The original file is left untouched as a backup.

To apply configuration changes while the script is still running (i.e. console is still open), simply restart the Minecraft server.  
No need to restart the script.

## Screenshots

<details>
  <summary>📸 Click to view screenshots</summary>

  #### Full Setup Wizard 
  ![Screenshot of the setup wizard](https://raw.githubusercontent.com/GarnServo/mc-startup-script/main/imgs/Setup-Wizard.png)
  #### EULA Acceptance
  ![Screenshot of the EULA acceptance dialogue](https://raw.githubusercontent.com/GarnServo/mc-startup-script/main/imgs/EULA.png)
  #### Server Start-up
  ![Screenshot of the server startup text](https://raw.githubusercontent.com/GarnServo/mc-startup-script/main/imgs/Server-Start.png)
  #### Server Stop and Menu
  ![Screenshot of the server stop text and the menu](https://raw.githubusercontent.com/GarnServo/mc-startup-script/main/imgs/Server-Stop.png)
  #### How Friends Can Join
  ![Screenshot of the page showing how friends can join](https://raw.githubusercontent.com/GarnServo/mc-startup-script/main/imgs/Join-Help.png)
</details>



## Functionality
### First Launch/Initial Setup
- [X] Lists the servers in the folder, or downloads one. Downloads are checked against the project's published checksum. Fabric doesn't publish one for its server jar.
- [X] Detects the Minecraft version and picks a suitable Java. A downloaded Java is kept in `config/java` and doesn't affect other programs.
- [X] Suggests how much RAM to use, based on total and free memory.
- [X] Calculates JVM flags, accepts your own, or uses none.
- [X] Asks about auto-restart, the server GUI and Discord notifications.
- [X] Asks for the server's name, player limit, difficulty and whitelist. Your other `server.properties` settings are left alone.
- [X] Shows a review, where individual settings can still be changed.
- [X] Asks you to accept Mojang's EULA.
### Normal Startup
- [X] Checks for updates to this script.
- [X] Follows a renamed server jar or moved Java without losing other settings.
- [X] Displays configuration to user and starts the server.
- [X] Reloads the configuration each time the server restarts.
### When the Server Stops
- [X] Sends a Discord message, if configured, that tells a crash from a normal stop.
- [X] Auto-restart on: restarts after a countdown, which pauses for longer after 5 stops in 5 minutes.
- [X] Auto-restart off: opens the menu.
### Backups
- [X] Saves a zip in `backups`, with either the world or everything (world, plugins, mods and settings). Offered before every server update.
- [X] Old backups are never deleted automatically.
- [X] A full backup includes your Discord webhook URL, so don't share it.
### Friends Joining
- [X] Shows the address for this PC and your network, and the steps for forwarding the port on your router.
- [X] Checks whether Windows Firewall or the whitelist will stop players. It never changes your firewall.
- [X] Can look up your public address, only if you say yes. This asks api.ipify.org.

New servers on recent Minecraft versions have the whitelist on, so nobody can join until you add them. That includes you. Type `whitelist add PlayerName` in the server window.

## Development
Run the offline tests with:
```
powershell -NoProfile -ExecutionPolicy Bypass -File tests\core.tests.ps1
```
## License
[GNU GPLv3](https://choosealicense.com/licenses/gpl-3.0/)
