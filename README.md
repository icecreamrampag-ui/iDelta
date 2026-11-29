# iDelta

**A native DELTARUNE port for iPhone and iPad: all 5 chapters.** Not streaming, not an emulator. The game runs on the GameMaker iOS engine, right on the phone.

**Нативный порт DELTARUNE для iPhone и iPad: все 5 глав.** Это не стриминг и не эмулятор: игра работает на движке GameMaker для iOS прямо на телефоне.

🌐 **[idelta.xyz](https://idelta.xyz)** · 📢 **[@idelta_project](https://t.me/idelta_project)** · ⬇ **[Releases](https://github.com/icecreamrampag-ui/iDelta/releases)**

> **You need your own copy of DELTARUNE on Steam.** This repository and the app contain **no game files**. The app downloads your game after a Steam ownership check, or builds the port from your own game folder.
>
> **Нужна своя купленная DELTARUNE в Steam.** Ни в репозитории, ни в приложении нет файлов игры. Приложение скачивает игру после проверки покупки в Steam или собирает порт из вашей папки игры.

## Install / Установка

1. Download the latest `.ipa` from [Releases](https://github.com/icecreamrampag-ui/iDelta/releases) or [idelta.xyz/download](https://idelta.xyz/download).
2. **iOS 14.0 – 17.0:** install with [TrollStore](https://ios.cfw.guide/installing-trollstore/) (no jailbreak). **iOS 17.0.1+:** use SideStore, AltStore or Sideloadly.
3. Open iDelta, sign in with Steam, play.

## What's here / Что здесь

`app/` is the native layer of the iOS app (`arch.mm`). It covers the launcher bridge, touch input, the Steam sign-in, the background game installer, the on-device VCDIFF patcher, game versions, mail and auto-backup. It also has the build workflows.

`app/` — нативная часть приложения для iOS (`arch.mm`) и файлы сборки.

`patch/` is the port patch, applied with [UndertaleModTool](https://github.com/UnderminersTeam/UndertaleModTool) (`ios_patch.csx` plus GML), the launcher (`launcher.html`) and the packing scripts.

`patch/` — патч порта (`ios_patch.csx` + GML через UndertaleModTool), лаунчер и упаковка.

**Not included:** the GameMaker iOS runner (a proprietary YoYo Games library), the server, DELTARUNE game files, keys and secrets.

**Не входит в репозиторий:** движок GameMaker для iOS (закрытая библиотека YoYo Games), сервер, файлы DELTARUNE, ключи и секреты.

## Disclaimer

iDelta is an unofficial fan project and is not affiliated with Toby Fox. DELTARUNE © Toby Fox. iDelta does not distribute the game.

Port by **Letoxin**, with Claude Code.
