#!/usr/bin/env bash

show_help() {
    echo "Commandes disponibles :"
    echo "  newvote     Créer un vote"
    echo "  closevote   Fermer un vote"
    echo "  rmvote      Supprimer un vote"
    echo "  editvote    Modifier un vote"
    echo "  catvote     Afficher un vote"
    echo "  repvote     Répondre à un vote"
    echo "  lsvote      Rechercher des votes"
    echo "  resultvote  Afficher les résultats"
    echo "  statvote    Générer un rapport PDF"
    echo "  sysvote     Générer les statistiques"
    echo "  help        Afficher cette aide"
    echo "  exit        Quitter"
}

cmd_whoami() {
  whoami
}