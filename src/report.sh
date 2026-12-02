#!/usr/bin/env bash

# Transforme un texte utilisateur en texte LaTeX sans interpréter ses commandes
latex_escape() {
    local text="$1" char i
    for (( i=0; i<${#text}; i++ )); do
        char="${text:i:1}"
        case "$char" in
            '\')
                printf '%s' '\textbackslash{}'
                ;;
            '&'|'%'|'$'|'#'|'_'|'{'|'}')
                printf '\\%s' "$char"
                ;;
            '~')
                printf '%s' '\textasciitilde{}'
                ;;
            '^')
                printf '%s' '\textasciicircum{}'
                ;;
            $'\n'|$'\r'|$'\t')
                printf ' '
                ;;
            *)
                printf '%s' "$char"
                ;;
        esac
    done
}

# Écrit le document LaTeX, les données proviennent de stat_vote()
write_vote_latex() {
    local create="$1" vote_def="$2" status="$3" results="$4" period_label="$5"
    local created_at vote_id display_name64 name64 question64 mode expires options64
    IFS='|' read -r _ _ _ created_at _ <<< "$create"
    IFS='|' read -r _ _ vote_id _ _ display_name64 name64 question64 mode expires options64 _ <<< "$vote_def"

    local name question author created_date end_date
    name=$(decode_field "$name64") || return 1
    question=$(decode_field "$question64") || return 1
    author=$(decode_field "$display_name64") || return 1
    author="${author:-Anonyme}"
    # transformer les timestamps en date
    created_date=$(date -d "@$created_at" '+%d/%m/%Y %H:%M') || return 1
    end_date=$(date -d "@$expires" '+%d/%m/%Y %H:%M') || return 1

    local options_text
    local -a options counts=()

    options_text=$(decode_field "$options64") || return 1
    mapfile -t options <<< "$options_text" || return 1

    local total_voters type value count i
    while IFS='|' read -r type value count; do
        case "$type" in
            PARTICIPANTS)
                total_voters="$value"
                ;;
            OPTION)
                counts[value-1]="$count"
                ;;
            *)
                return 1
                ;;
        esac
    done <<< "$results"

    case "$mode" in
        single)
            mode='Choix simple'
            ;;
        multiple)
            mode='Choix multiple'
            ;;
        *)
            return 1
            ;;
    esac
    case "$status" in
        OPEN)
            status='Ouvert'
            ;;
        CLOSED)
            status='Fermé'
            ;;
        EXPIRED)
            status='Expiré'
            ;;
        DELETED)
            status='Supprimé'
            ;;
        *)
            return 1
            ;;
    esac

    cat <<'EOF'
\documentclass[11pt,a4paper]{article}
\usepackage[utf8]{inputenc}
\usepackage[T1]{fontenc}
\usepackage[margin=2.3cm]{geometry}
\usepackage{xcolor}
\definecolor{voteBlue}{RGB}{40,77,112}
\setlength{\parindent}{0pt}
\setlength{\parskip}{5pt}
\begin{document}
{\small VOTESHELL \hfill Rapport statistique}\\[3pt]
\hrule
\vspace{8pt}
EOF

    printf '\\section*{%s}\n' "$(latex_escape "$name")"
    printf '\\textbf{Question :} %s\\par\n' "$(latex_escape "$question")"
    printf '\\textbf{Identifiant :} %s\\par\n' "$(latex_escape "$vote_id")"
    printf '\\textbf{Auteur :} %s\\par\n' "$(latex_escape "$author")"
    printf '\\textbf{Création :} %s\\par\n' "$created_date"
    printf '\\textbf{Fin prévue :} %s\\par\n' "$end_date"
    printf '\\textbf{Mode :} %s \\quad \\textbf{État :} %s\\par\n' "$mode" "$status"
    printf '\\section*{Résultats}\n'
    printf '\\textbf{Période :} %s\\par\n' "$(latex_escape "$period_label")"
    printf '\\textbf{Participants : %d}\\par\n' "$total_voters"

    local pct
    for (( i=0; i<${#options[@]}; i++ )); do
        pct=$(LC_ALL=C awk -v n="${counts[i]}" -v t="$total_voters" 'BEGIN { printf "%.1f", (t > 0 ? 100*n/t : 0) }') || return 1
        printf '\\medskip\n\\textbf{%d. %s}\\par\n' "$((i+1))" "$(latex_escape "${options[i]}")"
        printf '%d sélection(s) --- %s\\%%\\par\n' "${counts[i]}" "$pct"
        # La règle grise représente 100 % et la bleue le pourcentage obtenu
        printf '\\makebox[0pt][l]{\\textcolor{gray!20}{\\rule{100mm}{3mm}}}\\textcolor{voteBlue}{\\rule{%smm}{3mm}}\\par\n' "$pct"
    done

    if [[ "$mode" == 'Choix multiple' ]]; then
        printf '\\medskip\n{\\small La somme des pourcentages peut dépasser 100 \\%%.}\\par\n'
    fi
    if (( total_voters == 0 )); then
        printf '\\medskip\nAucun participant pour le moment.\\par\n'
    fi
    printf '%s\n' '\end{document}'
}

# Compile le LaTeX dans un dossier temporaire, puis copie uniquement le PDF
generate_vote_report() {
    if (( $# != 6 )); then
        echo 'Erreur : six paramètres attendus pour le rapport.' >&2
        return 1
    fi
    if ! command -v pdflatex >/dev/null 2>&1; then
        echo 'Erreur : pdflatex est nécessaire pour générer le PDF.' >&2
        return 1
    fi

    local output_file="$5"
    local temp_dir
    local period_label="$6"
    temp_dir=$(mktemp -d) || return 1

    if ! write_vote_latex "$1" "$2" "$3" "$4" "$period_label" > "$temp_dir/report.tex"; then
        echo 'Erreur : impossible de préparer le document LaTeX.' >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # Désactive l'exécution de commandes shell depuis LaTeX afin d'empêcher les injections de commandes système lors de la compilation
    # sous shell pour ne pas être affecté par le cd
    if ! (cd -- "$temp_dir" && pdflatex -no-shell-escape -halt-on-error -interaction=nonstopmode report.tex > compilation.log 2>&1); then
        echo 'Erreur : compilation LaTeX impossible.' >&2
        tail -n 25 -- "$temp_dir/compilation.log" >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # on renomme le fichier du rapport
    if ! cp -- "$temp_dir/report.pdf" "$output_file"; then
        rm -rf -- "$temp_dir"
        return 1
    fi

    rm -rf -- "$temp_dir"
    return 0
}

# Écrit le rapport d'activité du système à partir des statistiques de sys_vote()
write_system_latex() {
    if (( $# != 2 )); then
        echo "Erreur : deux paramètres attendus pour le document LaTeX." >&2
        return 1
    fi

    local results="$1" period_label="$2"
    local nb_create creators voters nb_vote_edit nb_close nb_delete
    local nb_reply nb_update_reply total_events
    local type value

    # Récupérer les compteurs produits par get_system_stats()
    while IFS='|' read -r type value; do
        case "$type" in
            VOTES_CREATED)
                nb_create="$value"
                ;;
            CREATORS)
                creators="$value"
                ;;
            VOTERS)
                voters="$value"
                  ;;
            EDIT_EVENTS)
                nb_vote_edit="$value"
                ;;
            CLOSE_EVENTS)
                nb_close="$value"
                ;;
            DELETE_EVENTS)
                nb_delete="$value"
                ;;
            REPLY_EVENTS)
                nb_reply="$value"
                ;;
            UPDATE_REPLY_EVENTS)
                nb_update_reply="$value"
                ;;
            TOTAL_EVENTS)
                total_events="$value"
                ;;
            *)
                return 1
                ;;
        esac
    done <<< "$results"

    # Même présentation que le rapport d'un vote individuel
    cat <<'EOF'
\documentclass[11pt,a4paper]{article}
\usepackage[utf8]{inputenc}
\usepackage[T1]{fontenc}
\usepackage[margin=2.3cm]{geometry}
\usepackage{xcolor}
\definecolor{voteBlue}{RGB}{40,77,112}
\setlength{\parindent}{0pt}
\setlength{\parskip}{5pt}
\begin{document}
{\small VOTESHELL \hfill Rapport système}\\[3pt]
\hrule
\vspace{8pt}
\section*{Statistiques du système}
EOF

    printf '\\textbf{Période :} %s\\par\n' "$(latex_escape "$period_label")"
    printf '\\textbf{Votes créés :} %d\\par\n' "$nb_create"
    printf '\\textbf{Créateurs distincts :} %d\\par\n' "$creators"
    printf '\\textbf{Votants distincts :} %d\\par\n' "$voters"
    printf '\\textbf{Événements enregistrés :} %d\\par\n' "$total_events"

    printf '%s\n' '{\small Les votants distincts sont les identités ayant répondu ou modifié une réponse pendant la période.}'
    printf '%s\n' '\section*{Répartition des événements}'

    # Chaque intitulé correspond au compteur de même indice
    local -a labels=("Créations de votes" "Modifications de votes" "Fermetures manuelles" "Suppressions" "Réponses initiales" "Modifications de réponses")
    local -a counts=("$nb_create" "$nb_vote_edit" "$nb_close" "$nb_delete" "$nb_reply" "$nb_update_reply")
    local i pct

    # Pourcentage de chaque type par rapport au nombre total d'événements
    for (( i=0; i<${#labels[@]}; i++ )); do
        pct=$(LC_ALL=C awk -v n="${counts[i]}" -v t="$total_events" 'BEGIN { printf "%.1f", (t > 0 ? 100*n/t : 0) }') || return 1
        printf '\\medskip\n\\textbf{%s}\\par\n' "${labels[i]}"
        printf '%d événement(s) --- %s\\%%\\par\n' "${counts[i]}" "$pct"
        # Même histogramme que dans write_vote_latex()
        printf '\\makebox[0pt][l]{\\textcolor{gray!20}{\\rule{100mm}{3mm}}}\\textcolor{voteBlue}{\\rule{%smm}{3mm}}\\par\n' "$pct"
    done

    if (( total_events == 0 )); then
        printf '%s\n' '\medskip Aucun événement enregistré pendant cette période.\par'
    fi

    printf '%s\n' '\end{document}'
}

# Compile le LaTeX dans un dossier temporaire, puis copie uniquement le PDF
generate_system_report() {
    if (( $# != 3 )); then
        echo "Erreur : trois paramètres attendus pour le rapport." >&2
        return 1
    fi

    if ! command -v pdflatex >/dev/null 2>&1; then
        echo 'Erreur : pdflatex est nécessaire pour générer le PDF.' >&2
        return 1
    fi

    local output_file="$2"
    local temp_dir
    local period_label="$3"
    temp_dir=$(mktemp -d) || return 1

    if ! write_system_latex "$1" "$period_label" > "$temp_dir/report.tex"; then
        echo 'Erreur : impossible de préparer le document LaTeX.' >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # Désactive l'exécution de commandes shell depuis LaTeX afin d'empêcher les injections de commandes système lors de la compilation
    # sous shell pour ne pas être affecté par le cd
    if ! (cd -- "$temp_dir" && pdflatex -no-shell-escape -halt-on-error -interaction=nonstopmode report.tex > compilation.log 2>&1); then
        echo 'Erreur : compilation LaTeX impossible.' >&2
        tail -n 25 -- "$temp_dir/compilation.log" >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # on renomme le fichier du rapport
    if ! cp -- "$temp_dir/report.pdf" "$output_file"; then
        rm -rf -- "$temp_dir"
        return 1
    fi

    rm -rf -- "$temp_dir"
    return 0
}