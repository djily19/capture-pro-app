# capture-pro

Application Mac pour faire des captures d'écran, les annoter, et enregistrer des vidéos de démo avec fond et caméra. Tout reste sur ton Mac, rien n'est envoyé en ligne.

## Ce qu'il te faut

- macOS 14 (Sonoma) ou plus récent
- Xcode 16 ou plus récent, ou les outils en ligne de commande d'Apple avec Swift 6

Pour installer les outils en ligne de commande :

```bash
xcode-select --install
```

## Installation

L'application se compile directement sur ton Mac.

```bash
git clone https://github.com/djily19/capture-pro-app.git
```

```bash
cd capture-pro-app
```

```bash
./app/build.sh
```

```bash
cp -R app/build/capture-pro.app /Applications/
```

```bash
open /Applications/capture-pro.app
```

L'application n'a pas d'icône dans le Dock : elle se trouve dans la barre des menus, en haut de l'écran.

## Autorisations

macOS te demandera d'autoriser l'enregistrement de l'écran, puis selon ce que tu utilises la caméra, le micro, l'accessibilité et la surveillance des saisies. Tout se gère dans Réglages Système > Confidentialité et sécurité. Après avoir autorisé l'enregistrement de l'écran, quitte l'application et relance-la.

Si tu n'as pas de certificat « Apple Development », l'application est signée localement. Après une mise à jour, macOS peut alors redemander les autorisations. Si une autorisation reste bloquée, retire capture-pro de la liste dans les réglages puis ajoute-la de nouveau.

## Raccourcis par défaut

| Action | Raccourci |
| --- | --- |
| Capturer une zone | ⌃⇧4 |
| Capturer l'écran entier | ⌃⇧3 |
| Capturer une fenêtre | ⌃⇧5 |
| Copier le texte d'une zone (OCR) | ⌃⇧6 |
| Capture défilante | ⌃⇧7 |
| Enregistrer une zone | ⌃⇧8 |
| Enregistrer un GIF | ⌃⇧9 |
| Enregistrer l'écran | ⌃⇧0 |
| Enregistrer une fenêtre | ⌃⇧W |
| Pause / reprise | ⌃⇧P |
| Recapturer la dernière zone | ⌃⇧R |
| Capture avec minuteur | ⌃⇧T |
| Historique | ⌃⇧H |

Ils se modifient dans les préférences.

## Extension Chrome (facultatif)

Elle sert à capturer une page web entière et à enregistrer un onglet.

1. Dans les préférences de capture-pro, onglet Chrome, clique sur « Ouvrir le dossier de l'extension ».
2. Ouvre `chrome://extensions` et active le mode développeur.
3. Clique sur « Charger l'extension non empaquetée » et choisis ce dossier.

## Mettre à jour

Depuis le dossier `capture-pro-app`, après avoir quitté l'application :

```bash
git pull && ./app/build.sh && rm -rf /Applications/capture-pro.app && cp -R app/build/capture-pro.app /Applications/
```
