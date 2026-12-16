# Heures

Appli de pointage des heures (PWA) : installable sur l'écran d'accueil, fonctionne hors connexion, synchronisée via Supabase (même compte que Budget, Camion, Cuisine et Chantiers, avec ses propres tables).

- **Salarié** : un calendrier ; chaque jour il ajoute un ou plusieurs chantiers avec ses heures (et une note s'il veut), et coche la case « Panier repas » quand il y a droit. Récap par semaine ou par mois.
- **Secrétaire** : voit les heures de toute l'équipe (semaine ou mois), les jours sans heures, valide les heures (le salarié ne peut plus les changer), corrige si besoin, exporte en tableur (.csv), suit les heures par chantier.
- **Codes** : la personne qui crée l'entreprise devient secrétaire et reçoit deux codes : le code salarié (à donner à l'équipe) et le code secrétaire.

Fichiers :
- `index.html` : toute l'appli
- `config.js` : URL et clé publique Supabase
- `supabase/heures.sql` : tables `heures_entreprises`, `heures_membres`, `heures_chantiers`, `heures_saisies`, règles d'accès et fonctions (déjà appliqués)
