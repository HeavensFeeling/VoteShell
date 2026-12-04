#!/usr/bin/env bash

show_help() {
    cat <<'HELP'
========== VoteShell | Guide des commandes ==========

GESTION DES VOTES

  newvote
      Créer un vote (saisie interactive).

  editvote [-i|-n] <vote>
      Modifier un vote ouvert sans réponse (auteur uniquement).

  closevote [-i|-n] <vote>
      Fermer un vote ouvert (auteur uniquement).

  rmvote [-i|-n] <vote>
      Supprimer un vote (auteur uniquement).

CONSULTATION ET PARTICIPATION

  lsvote [user|motif]
      Lister les votes non supprimés.
      Rechercher par identifiant ou nom exact de l'auteur,
      ou par motif dans le nom ou la question du vote.

  catvote [-i|-n] <vote>
      Afficher les informations et les propositions d'un vote.

  repvote [-m] [-i|-n] <vote> <choix...>
      Répondre avec les numéros des propositions.
      -m : modifier une réponse déjà enregistrée.

RÉSULTATS ET STATISTIQUES

  resultvote [-i|-n] <vote>
      Afficher les résultats sous forme d'histogramme.

  statvote [-i|-n] <vote> [début fin]
      Générer le rapport PDF d'un vote.

  statvote [-u] <user> [début fin]
      Générer le rapport PDF des votes non supprimés d'un auteur.

  sysvote [début fin]
      Générer le rapport PDF d'activité du système.

  Les rapports PDF sont enregistrés dans reports/.

JOURNAL ET RÉSEAU

  pull
      Récupérer et fusionner les journaux des pairs.

  push
      Diffuser le journal local aux pairs.

  clear
      Vider le journal local sans supprimer l'identité.
      Attention : les pairs peuvent restaurer les événements.

GÉNÉRAL

  help
      Afficher cette aide.

  exit / quit
      Quitter VoteShell.

OPTIONS ET PARAMÈTRES

  <vote>    Nom ou identifiant du vote (UUID).
  <user>    Identifiant cryptographique de l'auteur.
  -i        Rechercher par identifiant de vote.
  -n        Rechercher par nom de vote.
  -u        Rechercher par identifiant d'auteur (statvote).
  -m        Modifier une réponse existante (repvote).
  [...]     Paramètres facultatifs.
  |         Sépare les alternatives.

  Format des dates : AAAA-MM-JJ.
  Les dates de début et de fin sont incluses.
  Sans période, tout l'historique est pris en compte.

EXEMPLES

  lsvote Linux
  catvote -n "Langage préféré"
  repvote "Langage préféré" 1 3
  repvote -m "Langage préféré" 2
  statvote "Langage préféré" 2026-12-01 2026-12-31
  sysvote

  Astuce : utilisez Tab pour compléter les commandes.

=====================================================

HELP
}