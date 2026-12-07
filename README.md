# VoteShell

Projet de Systèmes et Réseaux réalisé en **Bash et AWK**.

VoteShell permet de créer des votes, d'y répondre, de consulter les résultats et de générer des rapports PDF depuis une interface en ligne de commande.
Le projet repose sur une architecture **pair à pair (P2P)** : chaque instance possède son propre journal d'événements et peut le synchroniser avec les autres instances, sans serveur central.

## Prérequis

Avant de lancer le projet, il faut disposer des éléments suivants :

- **Linux** avec les outils GNU
- **Bash** (version 5.3 ou supérieure pour l'autocomplétion des commandes) 
- **AWK** pour la lecture du journal et le calcul des résultats 
- **OpenSSL 3.x** pour la génération des clés et les signatures Ed25519 
- **flock** pour le verrouillage du journal 
- **socat** pour les communications réseau 
- **pdflatex** pour la génération des rapports PDF

Le programme fonctionne également avec Bash 5.2, sans l'autocomplétion des commandes.

## Lancement

Depuis la racine du projet :

```bash
chmod +x runvote
./runvote
```

Au premier lancement, le journal et l'identité de l'utilisateur sont initialisés automatiquement dans le dossier `data/`.
L'identifiant de l'utilisateur est affiché au démarrage.

Une fois dans VoteShell, la commande `help` permet d'afficher les commandes disponibles et `exit` permet de quitter le programme.

## Commandes utiles

### Gestion des votes

| Commande | Description |
| --- | --- |
| `newvote` | Créer un vote de manière interactive. |
| `editvote <vote>` | Modifier un vote ouvert n'ayant reçu aucune réponse. |
| `closevote <vote>` | Fermer un vote. |
| `rmvote <vote>` | Supprimer un vote. |
| `lsvote [user\|motif]` | Lister ou rechercher des votes non supprimés. |
| `catvote <vote>` | Consulter les informations d'un vote. |
| `repvote <vote> <choix...>` | Répondre à un vote. |
| `repvote -m <vote> <choix...>` | Modifier sa réponse. |

Seul l'auteur d'un vote peut le modifier, le fermer ou le supprimer.
Un vote peut être désigné par son nom (`-n`) ou son identifiant UUID (`-i`).

Exemple, après avoir créé un vote à choix multiples nommé `Langage préféré` :

```text
lsvote
catvote -n "Langage préféré"
repvote "Langage préféré" 1 3
repvote -m "Langage préféré" 2
resultvote "Langage préféré"
```

Les réponses sont données à partir des numéros des propositions. Les noms contenant des espaces doivent être placés entre guillemets.

### Résultats et statistiques

| Commande | Description |
| --- | --- |
| `resultvote <vote>` | Afficher les résultats sous forme d'histogramme. |
| `statvote <vote> [début fin]` | Générer le rapport PDF d'un vote. |
| `statvote -u <user> [début fin]` | Générer le rapport PDF des votes non supprimés d'un auteur. |
| `sysvote [début fin]` | Générer le rapport PDF d'activité du système. |

Exemples :

```text
statvote "Langage préféré"
statvote "Langage préféré" 2026-12-01 2026-12-31
sysvote 2026-12-01 2026-12-31
```

Les rapports sont enregistrés dans le dossier `reports/`.
Les périodes sont facultatives et les dates sont au format `AAAA-MM-JJ` (bornes incluses). Pour les statistiques d'un vote, la période filtre les événements de réponse.
Pour un vote à choix multiples, les pourcentages sont calculés par rapport au nombre de participants, leur somme peut donc dépasser 100 %.

## Configuration réseau

Les pairs sont configurés dans le fichier `data/peers.conf`, adresse IPv4 et port par ligne, séparés par `|`.

Exemple `peers.conf` :

```text
192.168.1.10|5000
192.168.1.30|5000
```

Variables de configuration :

- `VOTESHELL_PORT` : port d'écoute de l'instance (`5000` par défaut) ;
- `VOTESHELL_BIND` : adresse d'écoute (`127.0.0.1` par défaut).

Pour rendre une instance accessible depuis une autre machine du réseau local :

```bash
VOTESHELL_BIND=0.0.0.0 VOTESHELL_PORT=5000 ./runvote
```

Le port choisi doit être accessible depuis les autres machines. Les communications réseau ne sont pas chiffrées.

### Synchronisation

Chaque instance conserve son propre journal. La récupération des journaux des pairs est effectuée automatiquement au démarrage puis toutes les 30 secondes. Les nouveaux événements locaux déclenchent également une diffusion du journal.

Il est possible de lancer ces opérations manuellement :

- `pull` : récupérer et fusionner les journaux des pairs
- `push` : diffuser le journal local aux pairs

Les journaux reçus sont vérifiés avant d'être intégrés au journal local. Si une fusion produit un journal invalide, elle est refusée.

## Persistance et identité

Les opérations sur les votes sont enregistrées sous forme d'événements signés dans `data/events.log`.
Au redémarrage, le journal est vérifié et rejoué pour valider l'historique. L'état des votes est calculé à partir de ces événements.

Chaque utilisateur possède une paire de clés **Ed25519**. Son identifiant correspond au hash SHA-256 du fichier de sa clé publique.
La clé privée sert à signer les événements et la clé publique permet aux autres instances de vérifier ces signatures.

Principaux fichiers locaux :

- `data/events.log` : journal des événements 
- `data/identity/` : clés publique et privée de l'utilisateur 
- `data/peers.conf` : configuration des pairs 
- `data/network.log` : logs réseau 
- `data/.voteshell_history` : historique des commandes 
- `reports/` : rapports PDF générés

La suppression de la clé privée entraîne la perte de l'identité associée.

La commande `clear` permet de vider le journal local après confirmation, sans supprimer l'identité. Les événements peuvent ensuite être restaurés par synchronisation avec les pairs.

## Limites actuelles

- votes limités aux propositions prédéfinies (choix unique ou multiples) 
- une identité correspond à une paire de clés et non à une personne physique vérifiée 
- réponses associées à des identifiants cryptographiques : le système ne garantit pas le secret du bulletin 
- communications réseau non chiffrées 
- synchronisation du journal complet avec une taille maximale de transfert de 1 Mio 
- certaines opérations concurrentes réalisées avant la synchronisation des instances peuvent entraîner des conflits et empêcher la fusion des journaux
