# How To Use

1. Open **Roblox** and make sure the **keybind set in the script is the same as the keybind in Roblox** (axe, default `1`).
2. Stand at or near the **Christmas Egg**.
3. Double-click `App.ahk` (or `Start.bat` if AutoHotkey v2 isn't installed yet), then click **Yes** on the admin prompt.
4. **Hide popups** and make sure your **skins/wings aren't overly large**.
5. Press **`F1`** and **don't touch anything**. Calibration runs automatically.
   - If you see yourself missing houses too often (**on teleport only**), press **`F2`** to stop the script, **`F4`** to enable calibration at the start, then press **`F1`** again.

## Keys
| Key | Action |
| :---: | :--- |
| **`F1`** | Start (loops every hour) |
| **`F2`** | Stop |
| **`F3`** | Force close script |
| **`F4`** | Enable calibration at the next start |
| **`F5`** | Reload script |
| **`F8`** | Pause / resume |

## Quick Rules
- Don't move your mouse or rotate your camera while it runs.
- Keep the **Delivery List** on the right uncovered.
- Make sure the **Teleport GUI** is scrolled all the way up and clearly shows the **event world**.
- If a house is missed in **walk-first** mode, don't stop, recalibrate, or complain. It will fix itself on teleport.

---

# Discord Webhook Setup (Optional)

A webhook lets the script send alerts with a screenshot to a Discord channel, so you can check on it without being at your PC. You only do this once.

## What you need
- A **Discord account**.
- A **Discord server where you have the *Manage Webhooks* permission**. If you don't have one, create your own private server (steps below). It's free and takes a minute.

## Step 1: Create a private server (skip if you already have one)
1. Open Discord and click the **`+`** button at the bottom of the server list on the left.
2. Choose **Create My Own**, then **For me and my friends**.
3. Give it a name (for example `Macro Alerts`) and click **Create**.

## Step 2: Create the webhook
1. Pick the channel you want alerts in (for example `#general`), or create a new text channel just for the macro.
2. Hover over the channel name in the left sidebar and click the **gear icon** (**Edit Channel**).
3. Click **Integrations** in the left menu.
4. Click **Webhooks**, then **New Webhook**. A webhook named "Spidey Bot" (or similar) appears.
5. Click the new webhook to expand it.
6. *(Optional)* Change the **name** (for example `Present Macro`) and the **avatar**. This is just how the alerts look in chat.
7. Check that the **Channel** dropdown shows the channel you want.
8. Click **Copy Webhook URL**.
9. Click **Save Changes** at the bottom.

> **Can't see Integrations?** You don't have permission in that server. Use a server you own (Step 1) instead.

The URL you copied looks like this:

```
https://discord.com/api/webhooks/1234567890123456789/AbCdEf...
```

> **Keep this URL private.** Anyone who has it can post messages in your channel. Never share it or post it in public.

## Step 3: Add the webhook to the script
1. Open `App.ahk` so the app window shows.
2. At the bottom of the window, find the **Webhook** row and click **Set webhook**.
3. Paste the URL (`Ctrl+V`) into the box and click **OK**. The box hides what you paste, so it will look like dots. That's normal.
4. The script saves the URL and sends a **test message** straight away. Check your Discord channel for a message saying the webhook works.

If the app says **"That is not a Discord webhook URL. Nothing was saved."**, the URL was copied wrong. It must start with `https://discord.com/api/webhooks/`. Go back to Discord, click **Copy Webhook URL** again, and retry.

If no test message arrives, click the **Test** button next to **Set webhook** to send one again. If Discord rejects it, the webhook was most likely deleted or the URL is wrong, so create a new one and repeat Step 3.

The URL is stored encrypted on your PC only, outside the macro folder. To remove it, click **Clear**. To stop it working for good, also delete the webhook in Discord (**Edit Channel > Integrations > Webhooks**).

## Step 4 (optional): Get pinged on serious alerts
Without this, alerts post silently. To get a notification on your phone or PC when something important happens (like a failed rejoin):
1. In Discord, go to **User Settings > Advanced** and turn on **Developer Mode**.
2. Right-click your own name or avatar in a server and click **Copy User ID**. It is a long number (15 to 25 digits).
3. Close the script, then open `lib\config\settings.ini` in Notepad.
4. Under `[webhook]`, paste the number after `PingId=`, so it looks like `PingId=123456789012345678`.
5. Save the file, then reload the script with `F5` or reopen `App.ahk`.

## Choosing which alerts you get
Open `lib\config\settings.ini` and edit the lines under `[webhook]`. Set a line to `1` to turn it **on** or `0` to turn it **off**.

| Setting | Alert |
| :--- | :--- |
| `Disconnect` | Roblox disconnected |
| `Rejoin` | Rejoined your private server |
| `RejoinFail` | Could not rejoin (the script stopped or paused) |
| `Empty` | Gift station is empty (run finished) |
| `Hatch` | A rare egg hatch was spotted |
| `Axe` | Axe may not be equipped |
| `Error` | The script hit an error |
| `Warn` | Other warnings |
| `Started` | Script started (off by default) |

For hatch alerts, `HatchWords` is the list of rarities to watch for, separated by `|` (for example `HatchWords=Rare|Epic|Legendary|Mythic|Secret`). `HatchScanSecs` is how often it checks, in seconds (add the line under `[webhook]` if it isn't there; the default is `2`).

Always close the script before editing `settings.ini`, and reload afterwards.
