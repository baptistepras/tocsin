# Tocsin

*[English version](README.md)*

**Surveiller, journaliser et filtrer chaque commande que Claude Code exécute sur votre Mac.**

Le tocsin, c'est la cloche qu'on sonnait pour avertir d'un danger. Tocsin est une petite app macOS native qui fonctionne à côté de [Claude Code](https://code.claude.com). Elle enregistre chaque commande lancée par Claude, dans tous vos terminaux et tous vos projets. Elle affiche une courte bannière pour les commandes à connaître, et elle bloque les commandes dangereuses jusqu'à ce que vous cliquiez sur Autoriser ou Refuser.

> **État : en développement.** Rien n'est encore utilisable. L'avancement est suivi dans [plan.md](plan.md) (en anglais).
>
> **Claude Code bloque toutes les commandes ?** Voir [Sortie de secours](#sortie-de-secours).

<!-- Les captures d'écran viendront ici. -->

## Pourquoi

En mode auto, Claude Code exécute des dizaines de commandes par prompt. Le terminal les affiche, mais repliées, denses et rapides : en pratique, personne ne les lit. Certaines comptent pourtant : un `git push`, un `rm -rf`, un `brew install`, un `caffeinate` qui tourne pendant 48 heures.

Tocsin offre un **mode semi-automatique** : Claude continue de travailler seul, et vous gardez la main sur ce qui compte.

## Fonctionnement

Tocsin enregistre des [hooks](https://code.claude.com/docs/en/hooks) dans vos réglages Claude Code au niveau utilisateur. Avant chaque appel d'outil, un petit binaire compilé (`tocsin-hook`) classe la commande avec des règles locales, l'écrit dans le journal et prévient l'app. Seules les commandes rouges attendent votre réponse. Pour toutes les autres, le hook ne rend aucune décision : le fonctionnement normal des permissions de Claude Code ne change pas ([fonctionnement du hook](docs/hook.md), en anglais).

| Niveau | Signification | Bannière | Bloque |
|---|---|---|---|
| 🔴 Rouge | Peut abîmer votre Mac ou vos projets de façon irréversible : suppressions, écrasements, `git push` / `reset`, téléchargements, installations de paquets, réglages système, écritures hors du projet, lecture de secrets | Reste jusqu'à votre décision ou jusqu'au délai | Oui |
| 🟠 Orange | Une commande rouge que vous avez choisi de toujours autoriser | Quelques secondes | Non |
| 🟡 Jaune | Bon à savoir : scripts illisibles pour Tocsin, tâches en arrière-plan, opérations git réversibles, arrêt de processus | Quelques secondes | Non |
| ⚪ Normal | Tout le reste | Aucune, journal seulement | Non |

Quand une commande lance un script (Python, JavaScript, shell, R, Julia, notebooks, Makefiles, scripts de `package.json`, etc.), Tocsin lit le script et vérifie les commandes qu'il exécute. Un `rm -rf` écrit en clair à la ligne 42 de `train.py` rend toute la commande rouge, et la bannière indique `train.py:42 rm -rf`.

Si vous ne répondez pas à temps, ou si l'app n'est pas lancée, Claude Code revient à sa demande habituelle dans le terminal. Une commande n'est jamais autorisée en silence parce que Tocsin a échoué.

Les règles sont du JSON lisible ([format](docs/rules-format.md), en anglais). Vous pouvez déplacer des règles d'un niveau à l'autre, ajouter les vôtres et tester n'importe quelle commande dans les réglages.

## Installation depuis les sources

Prérequis : macOS 14 ou plus récent, et les Command Line Tools de Xcode (`xcode-select --install`). Xcode lui-même n'est pas nécessaire.

```sh
git clone https://github.com/baptistepras/tocsin.git
cd tocsin
make install
```

`make install` compile l'app et le hook, copie `Tocsin.app` dans `~/Applications` et ajoute les hooks de Tocsin à `~/.claude/settings.json`. Une sauvegarde horodatée de ce fichier est faite avant, et la commande affiche exactement ce qui a changé. Vos autres réglages ne sont pas modifiés.

Au premier lancement, Tocsin demande sa langue, explique les niveaux, vérifie les hooks (il peut les installer ou les réparer lui-même, avec la même sauvegarde) et propose de s'ouvrir à la connexion. Ouvert à la connexion, il démarre sans sa fenêtre. L'app affiche une bannière pour chaque appel jaune, orange ou rouge, et une fenêtre principale avec l'historique, ce qui tourne encore, les règles et les réglages. L'app surveille les réglages de Claude Code et le binaire du hook : si les hooks disparaissent (une mise à jour de Claude Code qui a réécrit le fichier, par exemple) ou si le binaire ne fonctionne plus, elle ouvre sa fenêtre avec une alerte et un bouton Réparer. Depuis un terminal, pour vérifier que les hooks sont en place et que le binaire fonctionne, lancez `"$HOME/Library/Application Support/Tocsin/bin/tocsin-hook" check-hooks`.

L'app est signée ad hoc pour votre propre Mac. Elle n'est pas notariée, ce qui ne pose pas de problème quand vous la compilez vous-même.

## Désinstallation

```sh
make uninstall              # supprime tout ce que Tocsin a installé
make uninstall KEEP_LOGS=1  # idem, mais conserve vos journaux
```

Cette commande retire, dans l'ordre : les entrées de hooks de Tocsin dans `~/.claude/settings.json` (et rien d'autre dans ce fichier), l'ouverture à la connexion, `Tocsin.app` et ses préférences, le binaire du hook et `~/Library/Application Support/Tocsin/`. Vous pouvez aussi désinstaller depuis l'app : Général > Désinstaller Tocsin…, avec le choix de garder les journaux.

## Sortie de secours

Par sécurité, Tocsin demande à Claude Code de bloquer une commande si le hook plante. Le revers : si le binaire du hook est cassé ou supprimé, **toutes** les commandes Bash de tous les projets sont bloquées, et Claude ne peut pas réparer lui-même. Ouvrez un terminal normal (pas Claude Code) et utilisez l'une de ces solutions :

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

## Confidentialité

- **Aucun accès réseau** à l'exécution, et aucune télémétrie. La classification repose sur des règles : pas d'IA, pas d'appel d'API.
- Tout reste dans `~/Library/Application Support/Tocsin/` : règles, réglages et journaux (JSONL, un dossier par jour, conservés 6 mois par défaut, et compressés en gzip après un délai de votre choix si vous le souhaitez). Les fichiers sont décrits dans [docs/storage.md](docs/storage.md) (en anglais).

## Limites

- L'inspection des scripts est une **analyse statique uniquement**. Tocsin voit les commandes écrites en clair dans le code. Les commandes construites à l'exécution, le code obscurci, les binaires compilés et le code situé à plus d'un import ne peuvent pas être analysés complètement : ils sont signalés en jaune avec une note.
- Les chemins stockés dans des variables ou calculés à l'exécution peuvent ne pas être résolus. `cd` est suivi au fil d'une ligne de commande, mais après `cd "$DIR"` les chemins relatifs sont inconnus.
- Une commande qui lit explicitement un secret (`cat .env`, `head ~/.ssh/id_rsa`) est rouge. Une recherche récursive dans un dossier qui contient des secrets (`grep -r token .`, `rg x ~`) n'est que jaune, avec la note « peut lire des secrets ». À noter : `rg` ignore par défaut les fichiers cachés et ceux listés dans `.gitignore`.
- Les règles sont des heuristiques. Prévoyez de les ajuster les premiers jours, avec le champ « Tester une commande » et l'éditeur de règles.
- Tocsin ne voit que les appels d'outils de Claude Code, pas les commandes que vous tapez vous-même.

## Feuille de route

Voir [plan.md](plan.md). Plus tard : des versions précompilées, un tap Homebrew, des portages Linux et Windows. Le moteur, les règles et le corpus de tests sont conçus pour être portables.

## Licence

Tocsin est **à source disponible et gratuit pour un usage non commercial**, sous la [PolyForm Noncommercial License 1.0.0](LICENSE). Ce n'est pas un logiciel open source au sens de l'OSI : un usage commercial nécessite une licence séparée de l'auteur.

Les contributions sont bienvenues. Voir [CONTRIBUTING.md](CONTRIBUTING.md) (en anglais).
