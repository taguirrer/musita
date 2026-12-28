# The beta

Until there is a Developer ID certificate, Musita is given out as a beta: signed with this Mac's own certificate, "Musita Dev", and not checked by Apple. macOS blocks it the first time, and each person allows it by hand. After that it updates itself with the betas that follow. For the public version, see [releasing.md](releasing.md).

All the betas share one GitHub release, `beta`, marked as a pre-release: the website and Homebrew ignore it. **The repository has to be public**: the copies already installed read `appcast.xml` there, without an account.

## Making one

From an up-to-date `main` with nothing uncommitted. The build number is its number of commits, and has to grow. Raise the version each time; 1.0.0 is kept for the public one.

```bash
scripts/release.sh 0.9.0 --beta
```

It leaves the installer and `appcast.xml` in `.build/dist`, and publishes nothing. Try the installer first. The first time, make the release:

```bash
gh release create beta --prerelease --target main --title "Musita beta" --notes "Not checked by Apple yet: how to open it is in the README."
```

Then, for each beta, the installer goes up before the list that announces it:

```bash
gh release upload beta .build/dist/Musita-0.9.0.dmg .build/dist/Musita-0.9.0.dmg.sha256
```

```bash
gh release upload beta .build/dist/appcast.xml --clobber
```

**That last one updates everyone**, without asking them: each copy looks every six hours.

## What to know

- **Always make them on the same Mac.** The certificate can't be taken out of its keychain, and to macOS an app signed with another one is a different app: the permissions would be asked again.
- **Keep a copy of the update key** somewhere safe ([releasing.md](releasing.md) says how to export it). Without it, no copy can be updated again.
- **To move everyone to the public version**, sign it with the same update key and upload its `appcast.xml` to the `beta` release too. The signature changes, so macOS asks for the permissions once more; the rest stays.

## The message, in Spanish

> Te paso Musita, una app para dictar y transcribir reuniones en el Mac sin que nada salga de él. Es la versión beta: se actualiza sola.
>
> Necesitas un Mac con chip de Apple (M1 o posterior), macOS 14.2 o posterior y, si descargas un modelo de voz, unos 3 GB libres.
>
> 1. Descárgala de https://github.com/taguirrer/musita/releases/tag/beta (el archivo acabado en .dmg), ábrelo y arrastra Musita a Aplicaciones.
> 2. Ábrela desde Aplicaciones. macOS dirá que no puede comprobarla, porque aún no está registrada en Apple. Cierra el aviso con «Aceptar», sin moverla a la papelera.
> 3. Ve a Ajustes del Sistema › Privacidad y seguridad, baja hasta «Seguridad» y pulsa «Abrir igualmente». El botón está ahí durante una hora desde que intentas abrirla. Confírmalo con tu contraseña. Solo hace falta esta vez.
> 4. Musita te guía con lo demás: eliges con qué motor empezar y pide el micrófono. Desde macOS 26 puedes usar el del propio Mac, sin descargar nada; los otros dos ocupan 1,6 y 2,4 GB. El permiso para pegar por ti es opcional.
>
> Para dictar, mantén la tecla ⌘ derecha, habla y suelta.
>
> Si algo falla, dime qué hacías y mándame el archivo Musita.log: en el Finder, Ir › Ir a la carpeta, y escribe ~/Library/Logs. Guarda horas, algún nombre de app y errores, no lo que dictas.

## The message, in English

> Here is Musita, an app to dictate and transcribe meetings on your Mac without anything leaving it. It's the beta, and it updates itself.
>
> You need a Mac with an Apple chip (M1 or later), macOS 14.2 or later and, if you download a speech model, about 3 GB free.
>
> 1. Download it from https://github.com/taguirrer/musita/releases/tag/beta (the file ending in .dmg), open it and drag Musita to Applications.
> 2. Open it from Applications. macOS will say it can't check it, because it isn't registered with Apple yet. Close the warning with "Done", without moving the app to the Trash.
> 3. Go to System Settings › Privacy & Security, scroll down to "Security" and click "Open Anyway". The button is there for an hour after you try to open the app. Confirm with your password. It's only needed this once.
> 4. Musita guides you through the rest: you pick an engine to start with and it asks for the microphone. From macOS 26 it can be the Mac's own, with nothing to download; the other two take 1.6 and 2.4 GB. The permission to paste for you is optional.
>
> To dictate, hold the right ⌘ key, talk and let go.
>
> If something goes wrong, tell me what you were doing and send me the file Musita.log: in the Finder, Go › Go to Folder, and type ~/Library/Logs. It has times, some app names and errors, not what you dictate.
