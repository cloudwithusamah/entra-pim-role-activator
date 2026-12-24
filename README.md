# PIM Role Activator

Activate all the Microsoft Entra ID and Azure roles you need, together, from one window. No more clicking through the portal one role at a time every morning.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/dark.png">
  <img src="docs/light.png" alt="The main window: eligible roles on the left, active roles with time left on the right" width="900">
</picture>

## Install

Open PowerShell and run:

```powershell
irm https://raw.githubusercontent.com/cloudwithusamah/entra-pim-role-activator/main/install.ps1 | iex
```

It installs for your user only and needs no admin rights. Open **PIM Role Activator** from the Start menu or desktop. Run the same command again to update.

You're about to sign in with a privileged account, so read [install.ps1](install.ps1) first if you'd like to see what it does.

## What it does

- Lists every Entra ID and Azure resource role assigned to you as eligible, with search and filters
- Activates as many as you tick, with one reason and one duration
- Ticks a whole set of roles at once, using the built-in sets or your own
- Shows what's active now and how long each role has left
- Caps the duration at each role's policy maximum
- Tells you which roles are active, waiting for approval or failed, and why
- Light and dark themes
- `Ctrl+F` to search, `F5` to refresh

Want a look first? Choose **Try it with sample roles** on the start page. Nothing is sent to Microsoft.

## How to use it

**1. Sign in.** Choose whether to include Azure resource roles, then sign in with the account that holds your eligible roles. The first sign-in takes longer, because the app installs the Microsoft modules it needs. If you include Azure, you may be asked to sign in twice.

<img src="docs/welcome.png" alt="The start page with the sign-in button and the option to include Azure resource roles" width="700">

**2. Tick your roles.** Pick a role set to tick a whole group at once, or search and tick your own. **Save set** keeps the ticked roles as a set for next time.

**3. Set the reason and duration, then activate.** You see exactly what will be requested before anything is sent. **Max** uses the longest time each role's policy allows.

<img src="docs/confirm.png" alt="The confirmation listing each role, the reason and the duration" width="700">

**4. Check the results.** Each role shows as active, waiting for approval or failed, with the reason. Failed roles stay ticked so you can try them again.

<img src="docs/results.png" alt="Results after activating: each role shown as active, waiting for approval or failed" width="700">

**Active now** then counts down the time left on each role.

## If something goes wrong

Select **Show activity** at the bottom of the window to see what happened, or **Open log folder** for the full log. If you [open an issue](https://github.com/cloudwithusamah/entra-pim-role-activator/issues), remove account names, tenant IDs and resource names from the log first.

## Requirements

- Windows 10 or 11, with Windows PowerShell 5.1 or PowerShell 7
- Roles assigned to you as eligible in Privileged Identity Management (PIM)
- Access to the PowerShell Gallery the first time you sign in. The app installs the Microsoft Graph modules it needs, plus Az.Accounts for Azure roles, for your user only.

## Permissions

The app signs in as you, through Microsoft's own Graph PowerShell app, and asks for these delegated permissions. Your organisation may need an admin to approve them.

| Permission | Why |
| --- | --- |
| `RoleManagement.ReadWrite.Directory` | Read eligible roles and their PIM policies |
| `RoleAssignmentSchedule.ReadWrite.Directory` | Activate Entra ID roles |
| `User.Read` | Identify you |
| `Organization.Read.All` | Show the tenant name |

It can only activate roles you're already eligible for. The app sends nothing anywhere except to Microsoft.

## Known limits

- Entra ID roles you're eligible for through a group aren't listed yet
- Entra ID roles limited to an administrative unit can't be activated yet
- Roles whose policy needs a ticket number or an authentication context will fail
- PIM for Groups isn't supported

## Files on your PC

| What | Where |
| --- | --- |
| App | `%LOCALAPPDATA%\Programs\PIMRoleActivator` |
| Settings and saved sets | `%LOCALAPPDATA%\PIMRoleActivator\settings.json` |
| Logs, kept for 90 days | `%LOCALAPPDATA%\PIMRoleActivator\Logs` |

To remove it, uninstall **PIM Role Activator** from Windows Settings > Apps.

## Working on it

```powershell
.\PIMRoleActivator.ps1 -Demo          # run with sample roles
pwsh -File tests\Engine.Tests.ps1     # test the engine, no tenant needed
```

`lib/Engine.ps1` holds everything that talks to Microsoft, `lib/MainWindow.xaml` is the layout and `PIMRoleActivator.ps1` joins them up. Issues and pull requests are welcome.

## Licence

[MIT](LICENSE). This is an independent project and isn't affiliated with or endorsed by Microsoft.
