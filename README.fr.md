# Tocsin

*[English version](README.md)*

**Surveiller, journaliser et filtrer chaque commande que Claude Code exécute sur votre Mac.**

Le tocsin, c'est la cloche qu'on sonnait pour avertir d'un danger. Tocsin est une petite app macOS native qui fonctionne à côté de [Claude Code](https://code.claude.com). Elle enregistre chaque commande lancée par Claude, dans tous vos terminaux et tous vos projets. Elle affiche une courte bannière pour les commandes à connaître, et elle bloque les commandes dangereuses jusqu'à ce que vous cliquiez sur Autoriser ou Refuser.

> **Version 0.1.0**, pour macOS 14 ou plus récent, à compiler depuis les sources.
>
> **Claude Code bloque toutes les commandes ?** Voir [Sortie de secours](#sortie-de-secours).

<p align="center">
  <img src="docs/images/banners-fr.png" width="400" alt="Bannières : un git push rouge qui attend Autoriser ou Refuser, les choix de Toujours autoriser, un script jaune, un appel orange déjà autorisé, et un appel qui attend sa réponse dans le terminal">
</p>

![La page Historique : chaque appel avec son heure, son projet, sa commande et son issue, filtré par niveau, projet, session et date](docs/images/history-fr.png)

## Pourquoi

En mode auto, Claude Code exécute des dizaines de commandes par prompt. Le terminal les affiche, mais repliées, denses et rapides : en pratique, personne ne les lit. Certaines comptent pourtant : un `git push`, un `rm -rf`, un `brew install`, un `caffeinate` qui tourne pendant 48 heures.

Tocsin offre un **mode semi-automatique** : Claude continue de travailler seul, et vous gardez la main sur ce qui compte.

## Fonctionnement

Tocsin enregistre des [hooks](https://code.claude.com/docs/en/hooks) dans vos réglages Claude Code au niveau utilisateur. Avant chaque appel d'outil, un petit binaire compilé (`tocsin-hook`) classe l'appel avec des règles locales, l'écrit dans le journal et prévient l'app. Seuls les appels rouges attendent votre réponse. Pour tous les autres, le hook ne rend aucune décision : le fonctionnement normal des permissions de Claude Code ne change pas ([fonctionnement du hook](docs/hook.md), en anglais).

| Niveau | Signification | Bannière | Bloque |
|---|---|---|---|
| 🔴 Rouge | Peut abîmer votre Mac ou vos projets de façon irréversible : suppressions, écrasements, `git push` / `reset`, téléchargements, installations de paquets, réglages système, écritures hors du projet, lecture de secrets | Reste jusqu'à votre décision ou jusqu'au délai | Oui |
| 🟠 Orange | Une commande rouge que vous avez choisi de toujours autoriser | Quelques secondes | Non |
| 🟡 Jaune | Bon à savoir : scripts que Tocsin ne peut pas lire entièrement, tâches en arrière-plan, opérations git réversibles, arrêt de processus | Quelques secondes | Non |
| ⚪ Normal | Tout le reste | Aucune, journal seulement | Non |

- **Scripts.** Quand une commande lance un script (shell, Python, JavaScript et TypeScript, Ruby, Perl, PHP, Lua, R, Julia, Swift, Go, Rust, Java, Kotlin, C et C++, PowerShell, notebooks Jupyter, Makefiles, scripts de `package.json`, justfiles), Tocsin le lit, avec les fichiers locaux qu'il importe, et vérifie les commandes qu'ils exécutent. Un `rm -rf` écrit en clair à la ligne 42 de `train.py` rend toute la commande rouge, et la bannière indique `train.py:42 rm -rf` ([lecture des scripts](docs/script-inspection.md), en anglais).
- **Fichiers et web.** Les modifications de fichiers, les pages web et les recherches sont classées aussi : écrire hors du projet ou dans votre configuration du shell, de Git ou de SSH est rouge, tout comme lire un secret (`.env`, clés SSH).
- **Toujours autoriser.** Une bannière rouge propose de toujours autoriser la commande exacte dans ce projet, sa règle dans ce projet, ou sa règle partout. L'appel affiche alors une bannière orange et s'exécute. La page Toujours autorisés liste ces entrées, avec leur nombre d'utilisations, et permet de les révoquer.
- **Journaux.** Chaque appel est écrit dans des fichiers JSON Lines, un dossier par jour ([format](docs/log-format.md), en anglais). La page Historique les relit, avec des filtres et un export CSV ou Markdown.
- **Sécurité en cas d'échec.** Si vous ne répondez pas à temps, ou si l'app n'est pas lancée, Claude Code revient à sa demande habituelle dans le terminal. Une commande n'est jamais autorisée en silence parce que Tocsin a échoué.
- **Protection des outils.** Les commandes qui modifieraient les réglages ou les hooks de Claude Code, ou Tocsin lui-même, sont toujours rouges et ne peuvent jamais être toujours autorisées : Claude ne peut pas désactiver Tocsin sans demander.

## Installation

Prérequis :

- macOS 14 ou plus récent ;
- les Command Line Tools de Xcode (`xcode-select --install`), ou Xcode ;
- [Claude Code](https://code.claude.com).

```sh
git clone https://github.com/baptistepras/tocsin.git
cd tocsin
make install
```

`make install` compile l'app et le hook, copie `Tocsin.app` dans `~/Applications` et ajoute les entrées de hooks de Tocsin à `~/.claude/settings.json`. Une sauvegarde horodatée de ce fichier est faite avant (`settings.json.tocsin-backup-<date>`), et la commande affiche exactement ce qui a changé. Vos autres réglages ne sont pas modifiés. Le binaire du hook va dans `~/Library/Application Support/Tocsin/bin/`.

Au premier lancement, Tocsin demande sa langue, explique les niveaux, vérifie les hooks (il peut les installer ou les réparer lui-même, avec la même sauvegarde) et propose de s'ouvrir à la connexion. Ouvert à la connexion, il démarre sans sa fenêtre.

L'app surveille les réglages de Claude Code et le binaire du hook. Si les hooks disparaissent (une mise à jour de Claude Code qui a réécrit le fichier, par exemple) ou si le binaire ne fonctionne plus, elle ouvre sa fenêtre avec une alerte et un bouton Réparer. Depuis un terminal, `"$HOME/Library/Application Support/Tocsin/bin/tocsin-hook" check-hooks` indique si les hooks sont en place et si le binaire fonctionne.

L'app est signée ad hoc pour votre propre Mac. Elle n'est pas notariée, ce qui ne pose pas de problème quand vous la compilez vous-même.

## Réglages

Tous les réglages sont dans la fenêtre principale (Tocsin > Réglages…, ⌘,) et s'appliquent immédiatement. Les fichiers correspondants sont décrits dans [docs/storage.md](docs/storage.md) (en anglais).

| Page | Réglage | Par défaut |
| --- | --- | --- |
| Général | Langue | demandée au premier lancement (anglais ou français) |
| Général | Ouvrir à la connexion | activé |
| Général | Afficher dans le Dock, sur le bureau, dans la barre de menus | Dock et bureau activés, barre de menus désactivée |
| Général | Désactiver les protections : les appels rouges ne bloquent plus, mais ont toujours une bannière et une entrée de journal (la protection des outils bloque toujours) | désactivé |
| Bannières | Durée des bannières jaunes et orange (0 les garde jusqu'à leur fermeture) | 5 s chacune |
| Bannières | Délai de blocage rouge, avant que le terminal ne demande à la place (0 attend jusqu'aux 24 heures de Claude Code) | 120 s |
| Bannières | Son pour les bannières rouges | désactivé |
| Bannières | Bannières affichées à la fois (les autres attendent en dessous, les rouges d'abord) | 3 |
| Bannières | Position : six positions prédéfinies, ou placée à la main sur n'importe quel écran | en haut à droite |
| Bannières | Taille | 380 × 96 points |
| Bannières | Couleurs | rouge `#E5484D`, orange `#F76B15`, jaune `#FFC53D` |
| Journaux | Conservation, en heures, jours, semaines ou mois : un jour est supprimé une fois terminé depuis plus longtemps | 6 mois |
| Journaux | Compression des journaux des jours passés en gzip, environ 10 fois plus petits, après un délai qui doit être plus court que la conservation | désactivée ; après 7 jours une fois activée |
| Règles | Niveau de chaque règle (en la glissant dans une autre colonne), nouvelles règles, chemins sûrs et secrets, et un champ pour tester n'importe quelle commande | les règles de [Data/rules.json](Data/rules.json) |
| Règles | Lecture des scripts : profondeur d'import, et budgets par commande en temps, taille totale, nombre de fichiers et taille d'un fichier | 2 niveaux, 200 ms, 16 Mo, 200 fichiers, 1 Mo |

Les règles sont du JSON lisible ([format](docs/rules-format.md), en anglais), enregistré dans `~/Library/Application Support/Tocsin/rules.json` dès la première modification ; Revenir aux règles par défaut supprime ce fichier.

## Désinstallation

Depuis l'app : Général > Désinstaller Tocsin…, avec le choix de garder les journaux. Ou depuis le dépôt :

```sh
make uninstall              # supprime tout ce que Tocsin a installé
make uninstall KEEP_LOGS=1  # idem, mais conserve vos journaux
```

Cela retire, dans l'ordre : les entrées de hooks de Tocsin dans `~/.claude/settings.json` (et rien d'autre dans ce fichier, après une sauvegarde), l'ouverture à la connexion, `Tocsin.app` et ses préférences, le binaire du hook et `~/Library/Application Support/Tocsin/`.

## Sortie de secours

Par sécurité, Tocsin enregistre ses hooks pour que Claude Code bloque un appel quand le hook ne peut pas s'exécuter. Le revers : si le binaire du hook est cassé ou supprimé, **toutes** les commandes Bash de tous les projets sont bloquées, et Claude ne peut pas réparer lui-même. L'app le signale et propose Réparer. Sans l'app, ouvrez un terminal normal (pas Claude Code) et utilisez l'une de ces solutions :

```sh
# 1. Si le binaire du hook fonctionne encore
"$HOME/Library/Application Support/Tocsin/bin/tocsin-hook" uninstall-hooks

# 2. Script autonome, qui n'a pas besoin du binaire du hook
"$HOME/Library/Application Support/Tocsin/bin/tocsin-unhook"
# ou, depuis votre copie de ce dépôt
sh scripts/tocsin-unhook
```

Les deux ne retirent que les entrées de Tocsin, gardent une copie du fichier précédent à côté (`settings.json.tocsin-backup-<date>`), et ne changent rien si le fichier n'est pas un JSON valide. Une session Claude Code en cours prend le changement en compte immédiatement, sans redémarrage.

3. À la main : ouvrez `~/.claude/settings.json` dans un éditeur de texte et supprimez les entrées de hooks dont la `command` contient `tocsin-hook`. Pour couper rapidement et temporairement, vous pouvez à la place ajouter `"disableAllHooks": true` au premier niveau (cela désactive tous vos hooks, pas seulement ceux de Tocsin).

Relancez ensuite `make install` quand vous êtes prêt.

## Confidentialité et performances

- **Aucun accès réseau** à l'exécution, et aucune télémétrie. La classification repose sur des règles : pas d'IA, pas d'appel d'API.
- Tout reste dans `~/Library/Application Support/Tocsin/` : règles, réglages et journaux. Les journaux ne sont lisibles que par vous.
- Au repos, Tocsin n'utilise pas de CPU (aucune minuterie, aucune scrutation) et environ 45 Mo de mémoire. Le hook prend 7 à 17 ms par appel sur un Mac au repos ([mesures](docs/performance.md), en anglais).

## Limites

- La lecture des scripts est une **analyse statique uniquement**. Tocsin voit les commandes écrites en clair dans le code. Les commandes construites à l'exécution, le code obscurci, les binaires compilés, les paquets installés et le code situé à plus de niveaux d'import que la profondeur réglée ne peuvent pas être analysés complètement : ces appels sont signalés en jaune avec une note.
- Les chemins stockés dans des variables ou calculés à l'exécution peuvent ne pas être résolus. `cd` est suivi au fil d'une ligne de commande, mais après `cd "$DIR"` les chemins relatifs sont inconnus.
- Une commande qui lit explicitement un secret (`cat .env`, `head ~/.ssh/id_rsa`) est rouge. Une recherche récursive dans un dossier qui contient des secrets (`grep -r token .`, `rg x ~`) n'est que jaune, avec la note « may read secrets ». À noter : `rg` ignore par défaut les fichiers cachés et ceux listés dans `.gitignore`.
- Les règles sont des heuristiques. Prévoyez de les ajuster les premiers jours, avec le champ « Tester une commande » et l'éditeur de règles.
- Tocsin ne voit que les appels d'outils de Claude Code, pas les commandes que vous tapez vous-même.
- macOS uniquement pour l'instant.

## Documentation

La documentation détaillée est en anglais :

- [docs/hook.md](docs/hook.md) : ce que fait le hook à chaque événement, et ses commandes.
- [docs/script-inspection.md](docs/script-inspection.md) : comment les scripts sont lus, et les budgets.
- [docs/rules-format.md](docs/rules-format.md), [docs/log-format.md](docs/log-format.md), [docs/storage.md](docs/storage.md) : les fichiers.
- [docs/manual-tests.md](docs/manual-tests.md) : la liste de ce que seule une personne peut vérifier.
- [docs/performance.md](docs/performance.md) : les mesures.
- [docs/SPEC.md](docs/SPEC.md) et [docs/plan.md](docs/plan.md) : la conception, et comment la version 0.1.0 a été construite.

**Vous modifiez Tocsin avec un agent de code IA ?** Donnez-lui [docs/AGENTS.md](docs/AGENTS.md) (aussi pointé par `AGENTS.md` et `CLAUDE.md` à la racine). Il contient l'architecture, les commandes de compilation et de test, les conventions, les invariants à ne pas casser, la marche à suivre pour ajouter une règle, un réglage ou une langue, et la règle de licence que l'agent doit respecter.

## Feuille de route

Plus tard : des versions précompilées, un tap Homebrew, des portages Linux et Windows, d'autres agents qui ont des hooks. Le moteur, les règles et le corpus de tests sont conçus pour être portables. Voir « Future work » dans [docs/plan.md](docs/plan.md).

## Licence

Tocsin est **à source disponible et gratuit pour un usage non commercial**, sous la [PolyForm Noncommercial License 1.0.0](LICENSE). Ce n'est pas un logiciel open source au sens de l'OSI : un usage commercial nécessite une licence séparée de l'auteur.

Les contributions sont bienvenues. Voir [CONTRIBUTING.md](CONTRIBUTING.md) (en anglais).
