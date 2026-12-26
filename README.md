# FoodCoopShop Hofladen – Proxmox LXC Installer

Installiert **FoodCoopShop** (Open-Source-Hofladen-/Foodcoop-Management, AGPL-3.0)
als Docker-Compose-Stack in einem unprivilegierten Debian-13-LXC auf Proxmox VE.

> ⚠️ **Realitätscheck:** FoodCoopShop ist ein Bestell-/Guthaben-/Selbstbedienungssystem –
> **kein** QR-Türzugang, **kein** PayPal-/Kartenterminal und **keine** deutsche TSE-Kasse.
> Was geht und was nicht, steht in der Feature-Matrix in der ausführlichen README
> (wird nach dem Live-Test ergänzt).

## Installation (Proxmox-Host als root)

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/FoodCoopShopServer/main/install/foodcoopshop.sh)"
```

Update / Status / Entfernen:

```bash
CTID=<id> bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/FoodCoopShopServer/main/install/foodcoopshop.sh)" -- --update
CTID=<id> bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/FoodCoopShopServer/main/install/foodcoopshop.sh)" -- --status
CTID=<id> bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/FoodCoopShopServer/main/install/foodcoopshop.sh)" -- --uninstall --yes
```

Lizenz: MIT (Installer); FoodCoopShop selbst: AGPL-3.0.
