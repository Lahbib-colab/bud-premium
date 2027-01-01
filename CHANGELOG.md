# Journal des versions

Les numéros suivent `budVersion` dans `Sources/BudCore.swift`.

## 26.59 — Plus léger, plus rapide, Orkestral d'abord

**Orkestral d'abord, BUD en secours**
- Le ménage du courrier, le rangement des documents et le nettoyage sont confiés à Orkestral quand il est **installé et coché** dans « Applications reliées ». Sinon BUD les fait lui-même, sans message d'erreur. Avant, un Orkestral coché puis désinstallé donnait « Je ne trouve pas Orkestral » au lieu de faire la tâche.
- La liste des applications reliées signale celles qui ne sont pas installées.
- Les manifestes ne sont plus relus sur le disque à chaque message du chat, seulement quand le dossier `links` change.

**Retiré (superflu)**
- **La pilule flottante** : un second mode d'affichage qui doublait le notch. Le bouton du menu de la barre ouvre désormais le chat.
- **La maison 3D et le plan** (même moteur) : la grille et l'onglet Homekits restent. SceneKit n'est plus chargé au démarrage.
- **Les automatisations (règles)** : un troisième système d'automatisation, à côté du Flux et du Workspace. Le Flux n'a plus que le graphe des agents.
- **Les anciens habillages de l'avatar** (à plat, nacré, métal, BUDs, Lottie) : seul l'avatar 3D animé reste. Le dessin simple sert de secours si les images 3D manquent. Réglages › Avatar a un bouton « Voir ses humeurs ».
- En tout, environ 6 000 lignes et 16 fichiers d'animation en moins.

**Doublons corrigés**
- Une seule fonction de nom libre (« fichier 2.pdf ») pour le rangement, le nettoyage et les fichiers. Il y en avait deux, identiques.
- Retiré : deux gestionnaires de glisser-déposer (chat et Flux) jamais appelés, puisque seule la zone de dépôt de BUD reçoit les fichiers, et une fonction de parcours des dépôts devenue inutile.
- Le générateur aléatoire de Matter ne laisse plus passer un échec du système (même règle que celui de HomeKit).

**Plus rapide**
- **Le notch replié ne se redessine plus 15 fois par seconde en permanence.** Au repos, il change avec l'heure, une fois par minute. Les pulsations (agents au travail, alerte, pastille) gardent leur animation le temps qu'elles durent. C'était la principale charge de fond sur un Mac Intel.
- **Le chat ne reconstruit plus tout le fil à chaque message.** Les bulles inchangées sont gardées, et une question et sa réponse ne demandent qu'un seul redessin. L'attente artificielle d'un quart de seconde avant chaque réponse est retirée.
- Démarrage plus léger : SceneKit et les animations Lottie ne sont plus chargés.

## 26.58 — BUD confie le ménage à Orkestral

- **Applications reliées** (menu de la barre, ou « applications reliées » dans le chat) : cochez les applications à qui BUD peut confier des tâches.
- **« Nettoie ma boîte mail »** : BUD ouvre Orkestral, qui lit et analyse. Chaque proposition arrive dans « Demandes des agents », à cocher une par une. Rien n'est fait sans votre clic, et le résultat revient dans le chat.
- Aussi : « range mes documents », « nettoie mes photos », « fais le grand ménage ».
- Demande **Orkestral pour Mac 2.4.0** ou plus récent (Réglages › Relier à BUD).

## 26.57 — Le plantage « signal 4 » pendant l'affichage

Le rapport de plantage transmis (BUD 26.56, macOS 12.7.6, Mac mini Intel) montre :

    -[NSApplication _crashOnException:]
    +[CATransaction(NSCATransaction) NS_setFlushesWithDisplayLink]

Une exception Objective-C était levée pendant que macOS envoyait les calques de BUD à l'écran, et AppKit la change en plantage volontaire (SIGILL, « signal 4 »). À cet instant, la cause classique est un calque dont la position, la taille ou la transformation contient NaN ou l'infini, né d'une division par zéro dans une animation.

- **La parade, partout** : les réglages de géométrie de tous les calques (position, taille, cadre, point d'ancrage, transformation) sont vérifiés avant d'atteindre Core Animation. Une valeur invalide est remplacée par une valeur sûre : l'exception ne peut plus naître, BUD ne plante plus pour ça.
- **La source, notée** : chaque calque fautif est inscrit une fois (vue, propriété, pile d'appels) dans `crashes/geometrie.log`. Le prochain « Dernier plantage.txt » (commande « plantage ») l'inclut, pour corriger la division à la source.
- **Si BUD plante malgré tout**, le rapport contient désormais le nom et le motif exacts de l'exception, avec la pile d'appels au moment où elle a été levée. Avant, le rapport de macOS ne montrait que l'endroit où AppKit la changeait en plantage.
- **Danse** : une position de lecture invalide (infinie, NaN, négative) ou un tempo nul ne peuvent plus fausser l'instant de départ des animations.

## 26.56 — La corbeille se vide vraiment

« BUD ne vide pas la corbeille ? »

- **La cause** : depuis macOS 10.15, le dossier de la corbeille (~/.Trash) n'est lisible qu'avec « Accès complet au disque ». Sans lui, la lecture échouait en silence : BUD voyait une corbeille vide, affichait « 0 octet », annonçait « 0 élément » et ne supprimait rien.
- **Désormais**, quand la corbeille n'est pas lisible, BUD demande au **Finder** de la vider (exactement « Vider la corbeille » du menu Finder). macOS demande une fois l'autorisation : *Réglages Système › Confidentialité et sécurité › Automatisation › BUD › Finder*. Le script est fixe : rien de variable n'y est inséré.
- Le résultat est réel : nombre d'éléments supprimés (compté par le Finder avant et après), espace libéré mesuré sur le disque. Ce qui reste (élément verrouillé, en cours d'utilisation) est signalé.
- **Un refus est expliqué**, avec le réglage à cocher, au lieu d'un « 0 élément ».
- Dans Nettoyage, la ligne Corbeille affiche « via le Finder » au lieu de « 0 octet », et reste cochable.
- Valable pour le chat (« vide la corbeille »), le panneau Nettoyage et l'automatisation « Vider la corbeille » (toujours soumise à votre validation).

## 26.55 — Un redémarrage n'est plus « sans raison »

« BUD redémarre tout seul, sans raison. »

- **Ce qui se passe** : BUD n'installe jamais rien sans votre accord (la mise à jour attend votre clic). Un redémarrage seul, c'est le veilleur de la 26.52 qui rouvre BUD **après un plantage**. Il ne se déclenche que si BUD a réellement planté et que le plantage a été capté (journal non vide). Le plantage d'origine (« BUD se ferme seul ») n'est donc pas encore corrigé : sa cause exacte est dans le rapport enregistré à chaque fois.
- **BUD le dit franchement** : au redémarrage, une bulle « J'ai planté, puis redémarré », avec la cause. Le tiroir du Workspace a un bouton **Copier le rapport**.
- **Nouvelle commande du chat : « plantage »**. Elle donne la cause, et copie le rapport complet dans le presse-papiers. Rien n'est envoyé : vous le collez où vous voulez, par exemple dans la conversation où BUD est corrigé.
- **Fuite corrigée** : chaque relevé de mémoire (capsule Mémoire chaque seconde, Santé du Mac toutes les 2 s) ajoutait une référence au port Mach de l'hôte, jamais rendue. Le port est maintenant demandé une seule fois.

## 26.54 — Le glisser-déposer range de nouveau

« Je dépose un fichier du bureau : il n'est pas rangé, rien ne se passe. »

- **La cause** : depuis le Workspace (26.48), une carte en veille refusait *tout* lancement, même ceux que vous demandez. Or aucun profil n'active « Nettoyage & Rangement » : chaque dépôt était refusé, avec pour seule trace une ligne d'état fugitive. La désinstallation d'apps (même agent), et la mise en indésirables depuis le profil Maison (Cybersécurité en veille), étaient bloquées de la même façon.
- **La règle, désormais** : la veille coupe ce qui tourne **tout seul** (câbles du Workspace, relevés de fond, surveillance), jamais ce que vous demandez. Un glisser-déposer, « Exécuter », une commande du chat, une validation passent toujours. La carte reste en veille ensuite : pas d'activité de fond.
- Un dépôt pendant un rangement déjà en cours le dit (« Rangement déjà en cours ») au lieu de ne rien faire. Même chose pour tout agent déjà au travail.

## 26.53 — Glisser-déposer vérifié : rangement sûr, tuiles fiables

Chaque tuile a été revue. Le rangement a maintenant son propre moteur, testé en CI sur de vrais fichiers.

**Ranger**
- **Un dossier déposé n'est plus éparpillé.** Avant, BUD descendait dans tous ses sous-dossiers et dispersait chaque fichier dans les catégories : un projet ou une arborescence de photos perdait sa structure. Désormais, seuls les fichiers du premier niveau sont rangés ; les sous-dossiers restent entiers, à leur place, et BUD les compte.
- **Paquets entiers** : .app, .pages, .key, .numbers, .rtfd, .photoslibrary… sont déplacés comme un seul fichier. On ne descend plus dedans.
- **Rien dans un emplacement système** : /Applications, /System, /Library, ~/Library, la racine d'un disque, le dossier personnel. Une app glissée depuis Applications n'en sort plus (elle ne se mettrait plus à jour). iCloud Drive, Dropbox / Google Drive, les pièces jointes de Mail et la vignette d'une capture d'écran restent autorisés.
- **Un fichier déjà rangé n'est plus renommé « nom 2 »** quand on le dépose à nouveau : il est compté « déjà rangé ».
- **Le dossier de rangement**, ou un de ses parents, déposé par erreur ne se range pas dans lui-même.
- **Téléchargement en cours** (.crdownload, .part, .download…) : laissé en place.
- **Source en lecture seule** (disque image, volume verrouillé) : le fichier est copié et l'original n'a pas bougé. Avant, le déplacement copiait, échouait à effacer, et annonçait un échec en laissant un double.
- **Annuler** dit ce qui n'a pas pu revenir (place d'origine occupée : rien n'est écrasé). Une copie part à la corbeille. Avant, les échecs étaient passés sous silence.
- Le résumé dit tout : rangés, copiés, déjà rangés, sous-dossiers laissés entiers, laissés en place avec la raison. Cliquer une catégorie ouvre son dossier.
- Le survol d'un gros dossier ne fige plus BUD : seul le premier niveau est lu.

**Les tuiles**
- **Lâcher sur une tuile grisée ne fait plus autre chose à la place.** Avant, l'action par défaut (souvent le rangement) partait : on visait « Fusionner », et les fichiers étaient déplacés. Maintenant BUD dit pourquoi la tuile ne s'applique pas, et ne touche à rien.
- **Fusionner accepte les images** : PDF et images mêlés, dans l'ordre du dépôt ; chaque image devient une page (orientation appliquée, au format A4). Annuler en cours de fusion n'écrit aucun fichier.
- **Compresser** ne réencode plus un GIF animé en image fixe : il est laissé tel quel, et BUD le dit.
- Analyser, Texte (OCR) et Vers le Flux : vérifiés.

## 26.52 — BUD ne reste plus fermé après un plantage

« BUD se ferme seul au bout d'un certain temps. »

- **Relance automatique** : un petit veilleur attend la fin de BUD et le rouvre s'il a planté. Jamais après « Quitter BUD », une mise à jour ou un arrêt forcé. Au troisième plantage en 10 minutes, plus de relance : une boucle de plantages ne tourne pas indéfiniment.
- **Le plantage est capté et raconté.** Signaux (accès mémoire, erreur interne Swift — SIGILL sur Mac Intel, SIGTRAP sur Apple Silicon —, abandon) et exceptions non rattrapées sont écrits dans un journal, sur une pile à part pour capter aussi un débordement de pile. macOS produit toujours son propre rapport.
- **Au lancement suivant**, BUD le dit (ligne d'état, tiroir du Workspace) et écrit **« Dernier plantage.txt »** dans son dossier : le signal, la pile d'appels, et le résumé du rapport de macOS (type d'exception, fonctions du fil qui a planté). C'est le fichier à transmettre pour corriger la cause exacte.
- **Connexion Gmail** : une réponse arrivée juste après un délai d'attente était perdue, et écrite depuis un autre fil sans verrou. Le tampon est maintenant protégé, et rien n'est perdu.
- **Musique et météo** : une valeur infinie ou invalide (« inf », « nan ») venue d'AppleScript ou d'Open-Meteo faisait planter la conversion en entier. Elle vaut désormais 0.

## 26.51 — Indésirables et blocage : réparés

« ✕ Échec : Le dossier « [Gmail]/Spam » a refusé la copie » : la mise en indésirables et le blocage d'un expéditeur échouaient sans dire pourquoi.

- **Le déplacement est refait de bout en bout.**
  1. Le dossier est cherché par son rôle (`\Junk`, `\Trash`), puis par une seconde liste si la première échoue.
  2. BUD ne garde que les messages encore dans la boîte : un message déjà classé par Gmail ou sur le téléphone n'est plus un échec.
  3. `UID MOVE`, sinon `UID COPY` puis `UID EXPUNGE` de ces seuls messages. L'ancien `EXPUNGE` purgeait tout ce qui était marqué supprimé dans la boîte.
  4. **Repli propre à Gmail** : si le dossier Spam est masqué dans IMAP ou refuse la copie, BUD pose le libellé système `\Spam` (ou `\Trash`), comme le bouton « Spam » de Gmail.
  5. **Vérification** : une nouvelle recherche dans la boîte. Seuls les messages réellement sortis comptent comme déplacés.
- **Un refus montre la réponse exacte de Gmail.** Si le dossier n'est pas visible en IMAP, BUD indique le réglage : Gmail › Paramètres › Libellés › « Afficher dans IMAP ».
- La corbeille profite des mêmes réparations (son nom français, « [Gmail]/Corbeille », est trouvé par son rôle).
- **Bloquer agit aussi sur l'avenir** : les nouveaux messages d'un expéditeur ou d'un domaine bloqué partent dans les indésirables dès leur arrivée. Chaque déplacement est noté dans le tiroir du Workspace, et un refus du serveur aussi.
- Vérifié en CI : lecture des réponses LIST (rôle, nom français, littéral, guillemets, NIL), SEARCH, statuts et motifs de refus.

## 26.50 — Santé du Mac : les apps trop gourmandes, en direct

Un nouvel agent, **Santé du Mac**, dans le Flux et sur le canevas du Workspace.

**Le relevé**
- Toutes les 2 s, le temps processeur et l'empreinte mémoire (`ri_phys_footprint`, le chiffre « Mémoire » du Moniteur d'activité) de chaque processus, par `proc_pid_rusage(RUSAGE_INFO_V4)`. Les processus auxiliaires (Chrome Helper, WebContent…) sont rattachés à leur app par la filiation `proc_pidinfo` : une app = la somme de son arbre. Le processeur se compte comme dans le Moniteur d'activité (100 % = un cœur).
- Le Mac entier : charge processeur par les compteurs du noyau, mémoire occupée, espace libre du disque de démarrage (seuil repris des réglages, vérifié chaque minute).
- **Une alerte n'est confirmée qu'après 15 s d'affilée** au-dessus du seuil (processeur : 80 % gourmand, 180 % critique ; mémoire : 15 % de la RAM et au moins 2 Go, 30 % critique). Un seul relevé en dessous remet le compteur à zéro : un pic de compilation ou d'export ne déclenche rien.
- **En veille, rien ne tourne** : carte Santé du Mac sur Veille, ou profil Éco / Silence — aucun minuteur, aucun relevé. Elle fait partie des profils Travail et Maison.

**La courbe temps réel** (Core Animation)
- 60 relevés (2 min) dans un tampon circulaire ; courbe lissée (Catmull-Rom bornée, jamais de dépassement sur un pic), remplissage en dégradé, **seuil en pointillés**. Trois chemins remplacés par relevé, sans redessin de la vue ; abonnement seulement tant que la courbe est à l'écran.
- **Compacte** sur la carte du canevas ; **complète** dans le tiroir quand on sélectionne la carte : processeur et mémoire, app en tête, puis les **3 apps les plus gourmandes** avec icône, nom, CPU, RAM, jauge et boutons.
- La courbe vire à l'ambre sur une alerte, au rouge sur une alerte critique.

**Les actions, en un clic** (tiroir, panneau, inspecteur du Flux)
- **Afficher l'app** (la met au premier plan), **Quitter** (poliment : l'app peut demander d'enregistrer), **Ignorer 1 h**, **Toujours autoriser**.
- **Forcer à quitter** n'arrive jamais sans confirmation ; elle est proposée d'office si l'app ne s'est pas fermée en 4 s (« Afficher l'app » y est aussi, pour vérifier d'abord). Finder, Dock, Centre de contrôle et BUD lui-même ne sont jamais proposés.
- Les exclusions sont enregistrées dans `machealth.json` (dossier de BUD, sur ce Mac) ; une sourdine expire seule au bout d'une heure. **Effacer les exclusions** dans l'inspecteur du Flux.

**Réactions**
- Point de la carte **ambre** (app gourmande) ou **rouge** (critique) ; BUD passe en **alerte** tant qu'une alerte tient, et se calme quand elle retombe.
- **La sortie se câble** : une alerte part dans les câbles de la carte — Santé du Mac → Nettoyage & Rangement lance l'analyse du nettoyage sur une alerte disque, par exemple. Une fois par alerte et par 10 minutes au plus.
- Le chat (« processeur », « mémoire », « RAM »…) ajoute processeur, mémoire, les 3 apps en tête et les alertes en cours.

**Vérifié en CI** : tampon de 60, fenêtre de 15 s (creux, double suivi), sourdine et expiration, enregistrement, seuils, conversion des ticks Apple Silicon / Intel, courbe bornée au cadre.

## 26.49 — Le plein écran, c'est le canevas seul

- Le **BUD Workspace** plein écran ne montre plus la boîte mail : plus de bascule Flux / Courrier, plus de panneau Courrier prêté. La fenêtre est réservée au canevas façon n8n (cartes, câbles, profils, tiroir des événements, BUD).
- Le bouton « Plein écran » quitte l'en-tête de **Courrier** ; il reste dans celui du **Flux**, et **⌘⌃F** ouvre toujours le canevas, quel que soit l'onglet.
- Inchangé : la carte Courrier du canevas (activation, synchro, câble vers Cybersécurité), le témoin « Synchro auto » de la barre et le courrier en direct (IMAP IDLE). Dans le tiroir, « Ouvrir le mail » ouvre le message seul dans le lecteur, comme avant.

## 26.48 — BUD Workspace : Flux et Courrier en plein écran

**« Plein écran »** dans les en-têtes de Flux et de Courrier, ou **⌘⌃F** : BUD referme le notch et le popover, ouvre une fenêtre dédiée et la passe en plein écran. Quitter le plein écran (bouton vert, ⌘⌃F, Échap ou « Quitter ») referme la fenêtre ; le panneau Courrier, prêté tel quel, retrouve exactement sa place et son état. Le temps du Workspace, BUD prend une icône dans le Dock et une place dans ⌘⇥, pour qu'on retrouve la fenêtre comme n'importe quelle autre.

**Le canevas façon n8n**
- **Cartes déplaçables** : Courrier, Cybersécurité, Fichiers & OCR, Météo & Maison, Nettoyage, et tout agent ajouté au registre. Il faut glisser de 4 pt pour déplacer : en deçà, c'est un clic (sélection, interrupteur, Exécuter). Aimant sur une grille de 16 pt, place enregistrée dans `workspace.json` ; **Réinitialiser la disposition** la rétablit.
- **Câblage à la souris** : on tire d'un port de sortie (à droite) vers un port d'entrée (à gauche) ; une courbe en pointillés suit la souris, et vire au rouge si le câble fermerait une boucle — refusée, même indirecte. Un câble se supprime par **clic droit**, ou en le sélectionnant puis **Suppr**.
- **Un câble déclenche** : un message qui arrive lance ce que Courrier relie (Cybersécurité par défaut) ; un agent qui finit lance le suivant. Une **impulsion lumineuse** parcourt le câble.
- **Navigation** : ⌘+ / ⌘− / ⌘0, bouton 100 %, pincement ou ⌘ + molette ; on se déplace en glissant le fond ou à la molette / au trackpad ; « Tout afficher ».
- **Point d'état unifié** : gris en veille, vert prêt, cyan pulsant en cours, ambre action requise, rouge alerte ou erreur. **Exécuter** sur chaque carte (Synchroniser pour Courrier), interrupteur **Actif / Veille**, menu contextuel.
- **BUD** en bas à droite, avec son halo : il travaille quand un agent tourne, s'alarme sur une détection, saute de joie à une réussite. Un clic : il dit où en est le flux.

**Profils rapides** : **Travail** (Courrier, Cybersécurité, Fichiers & OCR), **Maison** (Météo & Maison, Courrier), **Éco / Silence** (Cybersécurité seule).
- **En veille, rien ne tourne.** Courrier : sondage, relevé de fond et session IDLE arrêtés — plus aucune connexion. Un agent : son exécution en cours est interrompue, et un portier refuse de le lancer d'où que vienne la demande (Flux, chat, notch, câbles), en disant pourquoi. Les autres agents ne travaillent que sur demande : en veille, ils ne coûtent rien.

**Tiroir des alertes et événements** (repliable) : messages arrivés (dangereux en rouge, suspects en ambre), résultats des agents, câbles et profils ; filtres par carte (un clic sur une carte filtre aussi) ; actions rapides **Ouvrir le mail**, **Indésirables** (avec confirmation), **Ouvrir le dossier**, **Valider…**.

**Courrier en direct : IMAP IDLE**
- Le serveur prévient BUD à l'instant où un message arrive, au lieu d'un sondage toutes les 90 s. Session sur son propre fil, en lecture seule (EXAMINE : rien n'est marqué lu), **renouvelée toutes les 24 minutes**.
- **Relevé incrémental par UID** : seuls les messages arrivés depuis le dernier relevé sont rapatriés ; une suppression ou un changement de drapeau ailleurs déclenche le relevé complet.
- **Reprise automatique** : retour du réseau (NWPathMonitor), réveil du Mac, serveur qui ferme — la session repart seule, après une attente croissante (2 s à 2 min). Le sondage reste en secours, en pause tant que le direct écoute.
- Témoin dans la barre : **Synchro auto : Actif (direct) · Synchronisé à HH:mm**, et un bouton de synchronisation manuelle.
- Nouvelle connexion TLS à réception continue pour IDLE : une attente qui expire ne perd plus ce qui arrive ensuite.

- La CI vérifie la grille, le seuil de glissement, le refus des boucles, le clic sur un câble, les profils, le point d'état, la lecture des réponses IDLE et l'enregistrement de la disposition.

## 26.47 — Identifier un morceau

**Musique → « Identifier un morceau »** : BUD écoute avec le micro et retrouve le titre de ce qui passe autour de vous (radio, enceinte, film, café).

- **Le déroulé** : vérification de la clé, du micro et de son autorisation, puis écoute (niveau du micro en direct, durée). Une première recherche part à 6 s ; si rien n'est trouvé, l'écoute continue et une seconde part à 11 s avec tout l'extrait. Le micro est coupé dès qu'un morceau est trouvé.
- **La carte du morceau** : pochette, titre, artiste, album, genres, moment de l'extrait ; **Ouvrir dans Apple Music**, **Page du morceau** (toutes les plateformes), **Copier**, **Recommencer**.
- **Depuis le chat** : « identifie ce morceau », « shazam », « qu'est-ce qui passe à la radio ? » — BUD écoute et répond dans la discussion, avec les mêmes boutons. « C'est quoi cette musique ? » donne le morceau de Musique s'il en joue un, sinon BUD écoute.
- **BUD écoute aussi** : nouvel état d'avatar, tête penchée l'oreille tendue, regard fixé de côté, ondes qui partent de lui ; puis le saut de la réussite si le morceau est trouvé, et retour au calme sinon. Dans la barre des menus, une **pastille rouge bat tant que le micro est ouvert**.

**Pourquoi AudD et pas ShazamKit.** Apple ne laisse ShazamKit identifier un morceau que pour les apps signées avec un compte Apple Developer où le service ShazamKit est activé ; BUD étant signé sans compte, Shazam répondrait par l'erreur 202. AudD fonctionne tel quel, avec une clé que vous créez sur son tableau de bord (service payant à la requête, selon votre forfait).

**Confidentialité et sécurité.**
- La clé AudD se saisit dans la fiche, dans un champ masqué ; elle est rangée dans le **Trousseau** (Mac déverrouillé seulement, jamais synchronisée), jamais dans un fichier ni dans la discussion. « Changer la clé » et « Supprimer la clé » sont dans la fiche.
- BUD n'écoute **que quand vous le demandez**, 11 secondes au plus, au plus deux requêtes. L'extrait reste en mémoire, part dans le corps d'une requête HTTPS (la clé aussi, jamais dans l'URL), et n'est jamais écrit sur le disque.
- **Micro coupé sur-le-champ** (moteur arrêté, écoute retirée) à l'annulation, à la fermeture de la fiche, en changeant d'onglet, en repliant BUD, et en quittant l'application.
- Le texte d'autorisation du micro le dit désormais.

**Ce qui ne marche pas, dit clairement** : pas de micro branché (le cas d'un Mac mini sans micro externe), micro refusé (avec un bouton vers le bon volet des Réglages), entrée muette, pas de connexion, AudD injoignable ou trop lent, clé refusée (avec « Changer la clé ») ou forfait épuisé, extrait trop court, aucun morceau reconnu.

- La CI vérifie la lecture des réponses d'AudD (morceau, aucun résultat, erreurs sous leurs deux formes, réponse non JSON), la pochette, l'extrait WAV et le formulaire envoyé.

## 26.46 — BUD danse au rythme, et selon le genre

**Neuf façons de danser**, choisies d'après le genre du morceau dans Musique :

| Style | Genres (exemples) | La danse | Visage |
|---|---|---|---|
| Pop | pop, variété, K-pop | pas chassé gauche-droite, petit plié sur chaque temps | enthousiaste |
| Électro | dance, house, techno, électronique | il saute sur place, retombe écrasé sur le temps, quart de tour tous les deux temps | lunettes noires |
| Hip-hop | rap, trap, hip-hop | hochement de tête sur le temps, déhanché lent sur quatre | taquin |
| Rock | rock, métal, punk, alternatif | il secoue la tête, sec, d'un côté à l'autre à chaque temps | déterminé |
| Latino | latino, reggaeton, salsa, afrobeats | les hanches : glissé d'un côté à l'autre, le haut en contrepoint, plié sur le contretemps | rire |
| Reggae | reggae, dancehall, dub | le skank : il plie sur le contretemps, nonchalant | yeux fermés |
| Jazz & soul | jazz, soul, R&B, blues, funk | balancement souple sur quatre temps, claquement sur le 2 et le 4 | clin d'œil |
| Classique | classique, opéra, bande originale | il flotte, yeux fermés, comme un chef qui écoute | yeux fermés |
| Chill | ambient, lo-fi, trip-hop, folk | il se berce | yeux fermés |

Chaque style a aussi sa couleur de halo, qui bat sur les temps.

**Au tempo du morceau.** Le tempo vient de la balise BPM du morceau quand elle existe (ramenée au besoin à la moitié ou au double, dans la plage du style), sinon du tempo typique du genre. Les temps sont calés sur la position de lecture : le premier temps tombe au début du morceau, et BUD se recale si l'écart dépasse 80 ms. Les barres de l'égaliseur, dans l'aile du notch, battent au même tempo.

**Ce que BUD ne fait pas : écouter le son.** Une vraie détection des temps demanderait de capter l'audio du Mac (autorisation d'enregistrement, macOS 13 au moins). Un morceau sans balise BPM — c'est le cas de la plupart des titres d'Apple Music — se danse donc au tempo typique de son genre, pas au sien, et un morceau dont le premier temps ne tombe pas à 0:00 peut être légèrement décalé.

- Musique : BUD lit maintenant le **genre** et la **balise BPM** du morceau (AppleScript), et le genre de la notification que Musique diffuse à chaque morceau.
- Toute la danse est jouée par Core Animation : chaque mouvement (balancement, rebond, glissé, écrasement, halo) boucle sur son propre cycle, et tous partent du même premier temps.
- « Réduire les animations » : pas de danse, seulement le visage et la couleur du style.
- La CI vérifie 34 genres réels, le repli des tempos, et que chaque chorégraphie boucle sans à-coup.

## 26.45 — Un avatar vivant : BUD en Core Animation

BUD garde son corps 3D (les 30 expressions), mais tout ce qui le fait vivre est refait en **Core Animation** (`BudAvatarModel.swift`, `BudAvatarView.swift`) : un arbre de calques où chaque mouvement a le sien — saut, inclinaison, ressort, respiration — pour que les animations se composent au lieu de s'écraser. Ce qui boucle est joué par le serveur de rendu : le processus de BUD ne redessine rien à chaque image.

**Des yeux vectoriels sur le corps 3D.** Globe dégradé, pupille, deux reflets en parallaxe, paupière et trait de l'œil clos, sourcils d'alerte — posés exactement sur les yeux peints des poses. Au repos, les yeux fermés « ^ ^ » de `joyeux` sont recouverts d'un fondu de peau et remplacés par des yeux ouverts : BUD peut enfin suivre le curseur et cligner au repos. La CI le vérifie pixel par pixel.

**Une machine à états unique (`BudAvatarState`)**, partagée par tous les avatars (notch, panneau, popover, pilule) et l'icône de la barre des menus :
- **Repos** : respiration douce (0,98–1,02, volume conservé), clignements toutes les 3 à 6 s, parfois doubles.
- **Survol / curiosité** : regard plus ouvert, pupilles un peu dilatées, tête penchée, corps qui se penche vers le curseur.
- **Fichier glissé** : pupilles dilatées, halo qui bat, le regard suit le fichier.
- **Au travail** (agent du Flux, chat, Courrier, OCR) : balancement rythmé, regard pensif qui va et vient, halo bleu.
- **Alerte** (Cybersécurité, message dangereux) : sourcils marqués, micro-secousse amortie toutes les 3 s, halo ambre et rouge — jusqu'à ce que l'alerte soit vue (clic sur BUD, popover ouvert) ou traitée.
- **Réussite** : saut joyeux avec anticipation, écrasement à l'impact et petit rebond, yeux « ^ ^ ».
- **Musique** : pas à deux temps (~120 bpm), petit hochement, halo violet.
- **Veille** : la nuit, respiration ralentie.
- Chaque changement d'état : fondu de pose et ressort d'entrée (`CASpringAnimation`) avec écrasement.

**Interactif.** Le regard suit le curseur (zone de suivi, écoute locale des mouvements dans les fenêtres de BUD et le popover, échantillonnage borné à 20 Hz et seulement quand l'avatar est visible). Un clic : BUD se tasse sous le doigt, rebondit et fait un clin d'œil, puis l'action rapide — la discussion dans le notch (ou bascule Aperçu ↔ Chat), la discussion depuis le popover.

**Barre des menus synchronisée.** L'icône prend la pose de l'état ; une pastille bat doucement pendant un travail ou une alerte (avec un anneau pour l'alerte), passe au vert à la réussite, puis le calme revient.

**Branchements.** Les humeurs déjà envoyées par le chat, le Courrier, le Flux et le dépôt deviennent des états ; les agents qui tournent tiennent « au travail » ; la Cybersécurité tient l'alerte ; la lecture Apple Music tient la musique ; la nuit tient la veille.

**Accessibilité.** « Réduire les animations » est respecté : ni respiration, ni balancement, ni secousse, ni saut ; fondus seulement, regard sans inertie. Les anciens habillages (plat, premium, métal, logo) gardent leur dessin.

## 26.44 — Le hub du notch s'affiche enfin en entier

- **La cause** : le fond, le dessin de l'île et le hub (onglets, Agents, Chat) étaient créés à la taille de l'île repliée, alors que la fenêtre fait 20 points de plus avec les oreilles. Le redimensionnement automatique gardait ensuite ces marges fausses : le hub débordait largement hors de l'île, en largeur comme en hauteur. On ne voyait que les boutons Relancer / Ouvrir : ni l'en-tête à onglets, ni le nom et l'état de l'agent, ni la liste des agents à leurs couleurs à droite ; dans le Chat, le fil et le champ étaient décalés. Tout est maintenant créé à la taille réelle de la fenêtre.
- Même cause, effet plus discret : l'île était décalée de 10 points vers la gauche et son oreille droite rognée. Corrigé.
- **Rendu** : cartes plus sombres et plus nettes (bord sur le demi-point, rayon 18, léger reflet en haut), voile de couleur de l'état plus discret pour garder le texte lisible.

## 26.43 — Le notch passe vraiment devant la barre des menus

- **La vraie cause** : juste après avoir réglé son niveau, BUD déclarait la fenêtre du notch « panneau flottant » (`isFloatingPanel = true`) — et AppKit ramène alors d'office le niveau à « flottant », sous la barre des menus. Le réglage de la 26.42 était donc écrasé une ligne plus loin. Visible surtout sur les écrans sans encoche (Mac mini, écran externe, Monterey compris), où la barre des menus recouvre le haut de l'île.
- L'ordre est corrigé, et la fenêtre du notch **verrouille son niveau** : aucun réglage ultérieur ne peut plus la faire passer sous la barre des menus (barre des menus + 3, comme Coucou).

## 26.42 — Le notch passe au-dessus de la barre des menus

- La fenêtre du notch était au niveau « barre d'état » : sur les macOS récents, la barre des menus se dessinait par-dessus et ne laissait voir que le bas de l'île (les pieds de BUD). Elle est maintenant au niveau de Coucou, **barre des menus + 3** : l'île entière passe devant la barre, collée au bord haut de l'écran.
- Les fenêtres qui doivent rester devant le notch (lecteur de courrier, Raccourcis et aperçu) montent d'un cran, à barre des menus + 4.
- L'île n'entre plus dans le cycle des fenêtres (⌘`).

## 26.41 — Coins de l'île · thème foncé · menu rangé · agents dans le chat du notch

**Les coins de l'île.** macOS repoussait la fenêtre du notch sous la barre des menus : sur un écran sans encoche, les oreilles concaves pendaient dans le vide. L'île touche maintenant le bord haut de l'écran (par-dessus la barre des menus, comme Coucou), dans tous ses états : les oreilles s'y raccordent.

**Haute résolution.** Les 30 poses de BUD (240 px) étaient réduites d'un seul coup à ~30 px, ce qui crénelait le dessin, surtout sur un écran externe non Retina. Elles sont maintenant réduites par moitiés successives jusqu'à la taille réelle en pixels de l'écran, en haute qualité, et mises en cache.

**Thème foncé plus profond.** Noir légèrement bleuté (#08090B) et verre bien plus opaque (88 % au lieu de 60 % au réglage par défaut) : le fond d'écran ne remonte plus à travers le texte. La barre latérale a un fond à peine plus clair que le contenu, arrondi avec l'île. Le thème clair ne change pas.

**Menu réorganisé.** Quatre sections pour l'usage courant — **Assistant** (Compagnon, Chat, Agents, Flux), **Communication** (Courrier, Téléphone), **Organisation** (Tâches & notes, Focus), **Maison** (Maison, Météo, Musique) — et une section **Réglages** repliable en bas, qui range les onglets moins utilisés : Général, Stockage, Nettoyage, Rangement, Snippets, Presse-papiers. Un clic sur son titre l'ouvre (chevron qui tourne) ; elle s'ouvre seule si on choisit un de ses onglets ailleurs (raccourci, notification). Tout tient sans défiler quand elle est fermée.

**Le chat du notch a ses petits onglets d'agents.** En haut de la page Chat : **BUD** (la conversation habituelle), puis chaque agent à sa couleur, avec une pastille d'état. Choisir un agent change la puce et l'invite du champ :
- un agent qui prend un texte le reçoit (un lien à vérifier pour Cybersécurité) ; sinon **Entrée le lance** ;
- sa bulle tourne pendant le travail et affiche sa ligne d'avancement, puis son **résultat réel** (titre, principaux chiffres, texte produit) ; « Valider… » mène à la fiche d'approbation, « Ouvrir » au fichier produit ;
- c'est le vrai agent, le même que dans le Flux : rien de simulé.

## 26.40 — Agents et chat dans le notch · île haute qualité

**L'aperçu du notch a des onglets, comme Coucou : Aperçu · Agents · Chat** (`BudNotchHub.swift`).
- L'**en-tête** se place de part et d'autre de la caméra : les onglets à gauche (icône seule, le nom pour celui qui est choisi, sur un fond qui glisse de l'un à l'autre), à droite « N en cours », l'heure et un bouton **Agrandir** qui ouvre la même page dans le grand panneau.
- Chaque page a sa taille ; l'île **grandit sur un ressort** ou rétrécit sans rebond, puis la page arrive en fondu. BUD garde sa colonne à gauche d'une page à l'autre.
- **Agents** : la carte de l'agent en focus (icône teintée, état, dernier passage, ligne de travail qui **scintille** pendant qu'il tourne, arc qui tourne autour de l'icône), avec **Lancer / Relancer**, **Arrêter** ou **Valider…** selon son état. À droite, tous les agents et les **demandes en attente** (un clic ouvre la carte d'approbation). Ce sont les vrais agents : rien de simulé, et ce qui supprime ou modifie passe toujours par la fiche d'approbation.
- **Chat** : la même conversation que l'onglet Discussion, en bulles (les vôtres à droite, à l'accent), bulles d'outil avec leur pastille qui tourne, boutons d'action cliquables. Le champ envoie au même cerveau (outils, confirmations, IA en renfort) ; une puce dit qui répond — **Claude**, **IA locale** ou **BUD** seul. Entrée envoie, Échap replie.
- Ouvert sur Agents ou Chat, l'aperçu ne se replie qu'**après 60 s sans activité**, même si la souris s'en va (comme Coucou). Replié, il revient à l'Aperçu et rend le clavier.
- La pastille **Agents** de l'Aperçu ouvre la page Agents ; les raccourcis **Chat** et **Agents** ouvrent directement la page dans le notch.

**Rendu de l'île.**
- **Noir franc** dans tous les états hors grand panneau, avec les **oreilles concaves** de Coucou aux coins hauts : l'île coule dans le bord de l'écran comme le vrai notch.
- Un **voile de couleur** monte du bas selon ce qui se passe : accent au repos, bleu quand un agent travaille, ambre en alerte ; cartes `#141518` à bord fin.
- Toujours lisible : l'île est dessinée en thème sombre même quand BUD est en thème clair (boutons de la carte d'approbation compris).
- **Replié, les agents au travail s'allument dans l'aile droite** : une à quatre pastilles à leurs couleurs, qui respirent (la grille de Coucou).

## 26.39 — Barre latérale rangée · notch façon Coucou

**Les onglets sont rangés par sections**, à la manière de Coucou : petits titres en capitales espacées, lignes compactes.
- **Assistant** (Accueil, Discussion, Agents…), **Communication**, **Organisation**, **Maison**, **Mac** : l'ordre d'affichage ne dépend plus de l'ordre interne des panneaux.
- **Réglages est épinglé en bas**, toujours visible même quand la liste défile (il remonte quand le bandeau de mise à jour s'affiche).
- **Fini les lignes qui restent en surbrillance** : le survol est vérifié à chaque dessin (souris réellement dans la ligne et dans la zone visible), et réinitialisé quand la fenêtre change.
- La ligne sélectionnée défile automatiquement dans la vue ; infobulle avec le nom complet.

**Le notch épouse le vrai notch du Mac.**
- Sa largeur est mesurée sur l'écran (zones `auxiliaryTopLeftArea` / `auxiliaryTopRightArea`, macOS 12+) et recalculée quand on change d'écran ou de résolution.
- Replié, l'île est **noir franc** et prolonge la caméra : **BUD dans l'aile gauche**, et à droite **les alertes**, sinon **la musique** (pochette + égaliseur), sinon **l'heure** ; plus rien n'est caché sous la caméra.
- **Survol en deux temps** : l'île s'écarte aussitôt et BUD salue (*peek*), puis l'aperçu s'ouvre après 0,45 s si la souris reste ; elle se referme si on repart avant.
- **Animations à ressort** (ouverture 0,32 s légèrement rebondie, fermeture 0,24 s amortie) et contenu qui apparaît en fondu une fois l'île agrandie.
- Sans notch (écran externe, Mac plus ancien) : l'ancienne présentation est conservée.

## 26.38 — Nouvel écran de lancement

**Le splash est maintenant la vidéo de BUD** (8 s, le mot BUD qui s'anime, le Ü qui salue, rubans, bulles et confettis), dans une carte aux coins arrondis au centre de l'écran.
- Intégré au splash existant (`SplashWindow`) plutôt qu'ajouté à côté : il apparaît au lancement, avant la construction de l'interface, qu'il couvre sans la retarder.
- **Un clic le passe** ; « Cliquer pour passer » s'affiche discrètement après 1,5 s.
- L'**affiche** masque le délai de décodage de la première image ; fondu d'entrée 0,25 s, de sortie 0,6 s.
- Le **son** de la vidéo suit le réglage « Sons » de BUD (coupé s'il l'est).
- **Réduire les animations** (Réglages Système → Accessibilité) : l'affiche seule, un instant, sans vidéo.
- **Sans risque** : une vidéo illisible ferme le splash aussitôt, et un filet de sécurité le ferme au bout de 12 s quoi qu'il arrive. Si la vidéo manquait au paquet, l'ancien splash animé prend le relais.
- La vidéo fournie (1920 × 1080, 4,9 Mo) est réencodée en 1280 × 720 (1,2 Mo), largement assez pour une carte de 720 points sur écran Retina, pour ne pas alourdir l'installeur.

## 26.37 — BUD plus vivant · boutons Pilule et Réduire

**Des animations plus réalistes.** Les 30 expressions ne bougent plus par des sinusoïdes, mais par un petit corps physique (`BudBodyMotion.swift`) :
- **Il cligne des yeux** : sur les 12 expressions aux yeux ouverts, une paupière de la couleur de sa peau descend en 60 ms, tient, remonte en 110 ms, à intervalles irréguliers (2,4 à 5,8 s), parfois deux fois de suite. Pas quand il dort ni pendant un changement d'expression. Les yeux sont repérés une fois pour toutes (`Tools/bud-eyes.py` → `Art/budx-eyes.json`).
- **Il respire** : inspiration rapide, expiration lente, rythme qui varie un peu, plus ample en dormant.
- **Il conserve son volume** : étiré, il s'amincit ; écrasé, il s'élargit.
- **Il saute pour de vrai** quand il est content : accroupissement avant le saut, décollage étiré, gravité, écrasement à l'atterrissage d'autant plus fort que la chute était rapide, hauteur variable d'un saut à l'autre.
- **Le poids change de pied**, le corps penche vers le curseur avec un temps de retard, comme un corps qui a de l'inertie.
- **Chaque émotion a son corps** : tremblements par saccades quand il est fâché, sursaut puis frisson quand il est surpris, hoquets quand il pleure, cercle de tournis, balancement lent en dormant.
- **Les changements d'expression** commencent par un petit tassement qui masque le passage d'une image à l'autre (fondu de 0,12 s pendant le tassement).
- **Vérifié à la compilation** : stabilité des ressorts pour les 8 mouvements, sauts et impacts, clignements (et aucun en dormant), tassement d'entrée, et une planche d'images réelles des expressions qui sautent et clignent.

**Boutons Pilule et Réduire** : ils étaient posés à cheval sur le haut des panneaux et recouvraient la pastille du bandeau (« Vert menthe » dans Réglages) ainsi que des boutons et tuiles d'autres onglets (Maison, Flux, Courrier, Tâches, Stockage…). Ils sont maintenant dans la marge au-dessus des panneaux, avec une bulle d'aide.

**Réglages → Comportement** : les libellés des interrupteurs ne sont plus coupés (« Pilule flot… », « Regard s… », « Alertes a… ») : icône et interrupteur se resserrent, et un libellé trop long passe sur deux lignes. Le nom complet s'affiche aussi au survol.

## 26.36 — 30 expressions animées pour BUD

**L'habillage « Animé » joue désormais les 30 expressions 3D de BUD**, tirées de votre planche : joyeux, salut, enthousiaste, sceptique, question, amour, sanglots, fâché, surpris, émerveillé, cool, endormi, bisou, bâillement, étourdi, idée, triste, inquiet, clin d'œil, rire, boude, taquin, adore, choqué, gêné, stressé, déterminé, pleure, furieux, dort.
- **Détourées et alignées** : le fond vert est retiré (bords nettoyés du reflet vert), chaque expression est posée sur une toile de 240 points, les deux boules au même endroit — les changements d'expression ne font pas sauter le personnage.
- **Chaque humeur a ses expressions**, tirées au hasard pour ne pas se répéter : content → rire, enthousiaste, taquin, amour, adore, émerveillé ; triste → triste, inquiet, pleure, sanglots ; alerte → surpris, choqué, stressé ; réfléchit → sceptique, idée ; travaille → déterminé ; écoute → salut ; perplexe → question, gêné, inquiet ; fier → cool ; clin d'œil → clin d'œil, bisou.
- **Ce qui dépend du temps** : en veille, BUD bâille, puis s'endort (zzz), puis dort couché après une minute ; une contrariété qui dure plus de six secondes vire au rouge (furieux) ; au repos, une petite mimique toutes les 15 à 25 secondes (clin d'œil, rire, lunettes de soleil…).
- **Chaque expression bouge à sa façon** : respiration au repos, rebonds quand il est content, tremblement quand il est fâché, sursaut quand il est surpris, sanglots, balancement en dormant, tournis quand il est étourdi, et un salut qui se balance au lancement et au clic. Entrée de chaque expression par un petit « pop » amorti, fondu de 0,18 s entre deux.
- Rebond au clic, danse en musique, halo et voix s'appliquent toujours.
- Les animations vectorielles Lottie de la 26.35 restent en secours, si les images venaient à manquer.
- **Vérifié à la compilation** : les 30 images sont présentes, à fond transparent, sans vert résiduel, et alignées (haut des boules à 5 pixels près).

## 26.35 — BUD animé (Lottie)

**Un nouvel habillage, « Animé »** (Réglages → Habillage) : le compagnon BUD joue les sept animations Lottie fournies, partout où il apparaît — notch, panneau, pilule flottante, barre des menus, Flux.
- **Les états suivent ce que fait BUD** : *idle* au repos, *hello* au lancement et quand on clique ou salue, *thinking* quand il réfléchit, travaille ou écoute, *happy* quand une tâche réussit, *sleep* en veille, *dizzy* quand il n'a pas compris, *angry* sur une alerte ou un échec. Fondu de deux dixièmes entre deux états.
- **Rien de perdu** : rebond au clic, danse pendant la musique, balancement, halo d'ambiance et léger étirement quand il parle s'appliquent aussi à l'habillage animé. Les quatre autres habillages restent au choix.
- Une installation restée sur le logo **BUDs** passe à sa version animée, une seule fois ; un autre choix (à plat, nacré, métal) est gardé. Retour possible à tout moment dans Réglages → Habillage.
- **Lecteur Lottie natif** (`BudLottie.swift`, CoreGraphics) : BUD se compile sans Xcode ni gestionnaire de paquets, la bibliothèque Lottie d'Airbnb n'y avait pas sa place. Il lit les fichiers Lottie tels quels (calques de formes, ellipses, rectangles, tracés, remplissages, contours, transformations, images clés avec courbes d'accélération) et nomme ce qu'il ne sait pas rendre au lieu de l'ignorer. Moins de 0,2 ms par image.
- **Animations corrigées** : dans le kit, l'ordre des calques était inversé (le corps cachait le visage, dans n'importe quel lecteur Lottie) et le sourire de *idle* était hors du personnage. `Tools/fix-bud-lottie.py` documente et applique les deux corrections.
- **Ressources** : les sept fichiers sont dans `Art/`, embarqués par l'installeur et copiés dans l'app par `build.sh`, comme les illustrations. S'ils manquaient, BUD retomberait sur le logo, sans erreur, et le dirait dans les Réglages.
- **Vérifié à chaque compilation** : les sept animations sont chargées, toutes leurs fonctions rendues, le visage visible au-dessus du corps, le mouvement réel d'une image à l'autre, le coût mesuré ; une planche d'images réelles est produite.

## 26.34 — Matter · Maison lisible

**Matter, directement.** BUD a son propre réseau Matter, sur ce Mac (framework Matter d'Apple, macOS 13.3 ou plus récent) :
- **Ajouter un pont → Matter** : le code d'appairage à 11 chiffres (mis en forme `3497-011-2332`) ou le texte du QR code `MT:…`.
- **Déjà dans Apple Maison ?** Matter accepte plusieurs contrôleurs : dans l'app Maison, « Activer le mode d'appairage » donne un code temporaire ; BUD s'ajoute en second contrôleur, l'appareil reste dans Apple Maison.
- **Détection** : les appareils Matter en mode d'appairage (`_matterc._udp`) apparaissent avec « Appairer · Matter ».
- **Pilotage** : lampes et prises (marche/arrêt, niveau), volets (ouvrir, fermer, stop, position), thermostats (consigne, mode), capteurs de température, d'humidité, de contact et de présence, batterie. Un pont Matter (hub) montre chacun de ses appareils reliés. Cartes avec le badge **Matter** dans l'onglet Homekits.
- **Retirer** fait quitter le réseau de BUD à chaque appareil (RemoveFabric) ; ils restent dans leurs autres réseaux.
- La clé de la racine, l'IPK et le stockage du contrôleur restent au trousseau. Sur macOS 12, ou avec un SDK sans Matter, BUD dit pourquoi Matter manque ; le framework est lié faiblement et BUD démarre toujours sur Monterey (vérifié à la compilation).
- **Vérifié pour de vrai** : la CI appaire le cœur Matter de BUD à un appareil **matter.js** (implémentation indépendante) : code, certificats, session sécurisée, commandes, relecture, reprise du réseau après redémarrage, retrait.

**Maison sans texte rogné**
- La fenêtre « Ajouter un pont » défile : plus aucun champ ni bouton coupé, quelle que soit la hauteur (les formulaires Aqara et HomeKit débordaient).
- Les notes s'adaptent à leur texte au lieu d'un nombre de lignes fixe.
- Onglet Homekits : titre, résumé et état sur des lignes séparées ; l'écran d'accueil a la place de tout son texte.
- Grille Natif : des tuiles plus larges (au moins 230 points), et le nom complet, la pièce et le dernier message au survol de chaque tuile et carte.

## 26.33 — Maison : HomeKit en local, sans cloud ni clés de développeur

**HomeKit direct, par le code à 8 chiffres.** BUD devient lui-même un contrôleur HomeKit :
- **Détection** : « Détecter sur le réseau » liste les accessoires HomeKit (`_hap._tcp`), Matter (`_matter._tcp`) et TaHoma, avec adresse, port et état d'appairage (« prêt à appairer » ou « déjà appairé »).
- **Appairage** : « Utiliser » ouvre la connexion locale HomeKit par défaut ; le code se met en forme `123-45-678` pendant la frappe. Le protocole HAP est implémenté dans BUD : Pair-Setup (SRP-6a 3072 bits, SHA-512, Ed25519, ChaCha20-Poly1305), puis Pair-Verify (X25519) à chaque connexion. Les clés longues sont rangées au trousseau (Mac déverrouillé, cet appareil seulement) ; les clés de session ne sont jamais écrites.
- **Pilotage** : lecture et écriture des caractéristiques (`/characteristics`), notifications en direct (`EVENT`), image d'une caméra (`/resource`). Les erreurs de l'appareil sont dites telles quelles (« l'appareil ne répond pas », « valeur refusée »…).
- **Déjà dans Apple Maison ?** HomeKit n'accepte qu'un contrôleur principal : BUD l'explique et propose de piloter l'appareil via Apple Maison, ou de le libérer.
- **Retirer** un pont HomeKit retire aussi l'appairage sur l'appareil, qui redevient libre.
- Les identifiants cloud (TaHoma, Aqara, Netatmo, G3) passent dans **« Mode avancé / Cloud »**.

**Apple Maison, par Raccourcis.** macOS n'ouvre pas HomeKit aux apps AppKit : « Synchroniser avec Apple Maison » lit le dossier **« BUD Maison »** de l'app Raccourcis. « Salon · Allumer / Éteindre » devient un interrupteur, « Volets · Ouvrir / Fermer » un volet, « Salon · État » donne l'état réel, un autre nom devient une scène. Un assistant en deux étapes aide à créer le dossier et les raccourcis.

**Onglet Homekits** : une grille de cartes en verre sombre (HomeKit local et Apple Maison), avec icône, badge **HAP Local** ou **Apple Maison**, état en direct (en ligne, température, ouvert/fermé, allumé/éteint) et commande en un clic (interrupteur, volet, consigne, scène, aperçu caméra). L'ancien plan vu de dessus devient l'onglet **Plan**.

**Vérifié pour de vrai** : à chaque compilation, la CI appaire le client HomeKit de BUD à un accessoire **HAP-python** (implémentation indépendante) : code, vérification, lecture, écriture, notification, refus d'une valeur en lecture seule, refus d'un second appairage, refus de clés falsifiées, retrait puis ré-appairage.

## 26.32 — Analyse de documents · zone de dépôt lisible

**Analyser un fichier : d'où il vient, à quoi il sert.**
- Déposez un fichier sur l'encoche → nouvelle tuile **Analyser** (jusqu'à 3 fichiers), ou demandez dans le chat : « analyse le fichier devis », « d'où vient facture.pdf », « à quoi sert ce document contrat ». Un bouton *Analyser* apparaît aussi sous les résultats de recherche.
- **À quoi il sert** : le texte est lu (PDF, Word, RTF, HTML, texte ; OCR de Vision pour un PDF scanné ou une image) et classé : facture, devis, relevé bancaire, bulletin de paie, document fiscal, contrat, attestation, document médical, billet/réservation, commande, CV, courrier, notice, certificat d'étalonnage, ticket… avec les indices trouvés et ce qu'on en fait. Sinon, son type (photo, capture, installeur, archive…).
- **Champs clés** : en-tête/émetteur, montant (total, net à payer), numéro, date, échéance.
- **D'où il vient** : site de téléchargement et page d'origine, expéditeur d'une pièce jointe Mail, application qui l'a fait entrer et quand (quarantaine), application qui l'a produit, auteur, appareil photo, indices du chemin (Mail, Messages, WhatsApp, AirDrop, scanner, capture d'écran), dates.
- **Points d'attention** : IBAN ou numéro de sécurité sociale détecté (jamais recopié), exécutable venu d'Internet, téléchargement non chiffré.
- Tout est analysé sur le Mac. Le texte n'est envoyé à l'IA que sur un clic *Résumer avec l'IA ✦* (si elle est activée).

**Zone de dépôt lisible** : les tuiles ont désormais un fond opaque sur un flou sombre ; le contenu de la fenêtre ne transparaît plus, et le texte d'arrière-plan « Déposez vos fichiers » ne se superpose plus aux tuiles.

## 26.31 — Recherche de fichiers : corrigée

**Le problème** : la recherche passait par `NSMetadataQuery`, dont la collecte pouvait ne jamais se terminer ; la bulle tournait sans fin et rien ne s'affichait. Le parcours de secours, lui, pouvait aussi s'éterniser sur de gros dossiers.

**La correction** :
- La recherche passe maintenant par **`mdfind`**, l'outil de Spotlight, lancé hors du fil principal : même index, syntaxe stable de Monterey à Sequoia, aucune demande d'accès aux dossiers (il lit l'index, pas les fichiers).
- **Tout est borné** : 400 résultats lus au plus par dossier, 8 s au plus pour Spotlight, 4 s et 40 000 entrées au plus pour le parcours de secours (Bureau, Documents, Téléchargements).
- **Une réponse s'affiche toujours** : la liste, ou « aucun fichier » avec une suggestion. Une recherche remplacée par une nouvelle n'écrase plus la réponse de celle-ci.
- Les résultats restent triés du plus récent au plus ancien, avec *Ouvrir* et *Montrer dans le Finder*.

## 26.30 — Chercher des fichiers sur le Mac

BUD trouve vos fichiers **par leur nom ou leur extension**, depuis le chat, la pilule ou la voix :

- « cherche le fichier facture edf » · « où est mon dossier projets » · « cherche « devis 2026 » »
- « trouve les .pdf de cette semaine » · « *.dmg » · « mes fichiers psd » · « les swift »
- par famille : PDF, images / photos, vidéos, audio, Word, Excel / tableurs, présentations, archives, texte, installeurs
- dans un dossier (« dans les téléchargements », « sur le bureau », « dans mes documents »…) ou « partout »
- depuis : aujourd'hui, hier, cette semaine (ou « récents »), ce mois

Le nom se cherche mot à mot, sans tenir compte des majuscules ni des accents. Le moteur est **Spotlight** (NSMetadataQuery) : l'index existe déjà, la recherche prend quelques millisecondes et ne lit aucun fichier. Si Spotlight ne rend rien (index désactivé ou en reconstruction), BUD parcourt lui-même Bureau, Documents et Téléchargements, hors du fil principal et borné. Bibliothèques, fichiers cachés et corbeille sont exclus.

Les résultats arrivent dans une bulle — nom, dossier, taille, date, les plus récents d'abord — avec **Ouvrir** pour les trois premiers et **Montrer dans le Finder** pour tous. Rien ne s'ouvre sans un clic. En voix, BUD dit combien il en a trouvé et le plus récent. Dans la pilule, l'étiquette « ↵ Fichiers » annonce la recherche pendant la frappe. « Cherche … sur le web » reste une recherche web.

## 26.29 — Retour au comportement de la 26.27

Les changements de la 26.28 (tableau de bord dans le popover de la barre des menus) sont retirés : BUD se comporte de nouveau exactement comme en 26.27. Le clic sur l'icône de la barre des menus ouvre le popover de profil ; le tableau de bord s'ouvre sous le notch, comme avant. Le numéro de version avance pour que la mise à jour intégrée propose ce retour.

## 26.27 — BUD dans la barre des menus

**L'icône est BUD.** Son visage, dessiné à la taille de la barre des menus (cadre de 22 × 18 pt, jamais rogné, encoche ou pas), remplace le smiley générique. Un point d'état apparaît pendant l'**écoute** (rouge) et la **réflexion** (bleu), et une **pastille chiffrée** compte les demandes à valider. L'image ne se redessine qu'à un changement d'humeur ou d'état ; elle ne s'anime (6 images/s) que pendant l'écoute, la réflexion ou la parole.

**Clic : un popover de verre sous l'icône**, placé par macOS sous l'item (y compris sur les écrans à encoche), refermé au premier clic ailleurs. **Clic droit ou ⌃-clic : le menu classique**, inchangé. Si l'icône est masquée par l'encoche, le tableau de bord s'ouvre à la place.

**Le profil, complet et structuré**, dans ce popover :
- **Identité** : visage de BUD (avec ses alertes), votre prénom, depuis quand vous vous connaissez, tutoiement.
- **État** en pastilles qui vont à la ligne : voix, focus en cours (temps restant), demandes à valider, mails non lus, IA en renfort, notch ou pilule.
- **Ce que BUD sait de vous** — vos mots, rien de deviné : ville, anniversaire, métier, goûts, préférés, proches, souvenirs (huit lignes au plus, les autres sur « que sais-tu de moi ? »). Vide : un bouton *Me présenter*.
- **En ce moment** : météo, prochaine tâche, prochaine automatisation.
- **Accès rapides** : Parler, Courrier, Tâches, Flux, Agents, Réglages ; *Tableau de bord* ; *Pilule flottante* / *Revenir au notch*.
- La hauteur suit le contenu mesuré : aucun chevauchement, et un texte long passe à la ligne au lieu d'être coupé.

## 26.26 — La pastille Mini

La pilule flottante peut se réduire encore : **une pastille ronde de 56 pt** qui ne garde que l'avatar animé de BUD.

- **Trois états, en fondu (0,25 s)** : pastille Mini ↔ pilule ↔ conversation. Pour réduire : le bouton ⊙ à droite de la pilule, un **double-clic** sur son fond, ou *Réduire en pastille* (clic droit). En Mini, **un clic** rouvre la pilule (elle s'étire du côté libre de l'écran), **un double-clic** ouvre directement la conversation ; ⌘⌥K et ⌘⌥V la rouvrent aussi.
- **Collée au bord** : glissée n'importe où, la pastille revient se coller au bord d'écran le plus proche — gauche, droite, haut ou bas — avec 8 pt de marge.
- **Mémoire** : l'état choisi (mini, pilule, conversation) et les positions de la pilule et de la pastille sont retenus, **par écran**. Écran débranché ou résolution changée : la fenêtre revient à l'écran, la pastille contre son bord.
- **Indicateurs conservés** : le point d'état (rouge écoute, bleu réflexion, orange notification) reste dans le cercle, jamais rogné ; l'avatar réagit aux notifications.
- La pilule se déplace désormais par sa barre elle-même (glisser natif), ce qui permet de reconnaître le double-clic.

## 26.25 — La pilule flottante libre

Un second mode d'affichage, en complément du notch : **BUD devient une pilule de verre** que l'on pose où l'on veut. Activable depuis le bouton ⬭ de l'en-tête du tableau de bord, *Réglages → Pilule flottante libre*, ou le menu de la barre des menus ; « Revenir au notch » dans son menu contextuel.

- **Rétractée (340 × 46)** : l'avatar de BUD (avec un point d'état : rouge en écoute, bleu en réflexion, orange pour une notification), le champ *« Rechercher ou discuter avec BUD… »*, le micro, et le bouton de déploiement.
- **Déployée (380 × 440)** : la conversation — la même que celle du tableau de bord, un seul fil pour deux vues —, les pilules Outils, Terminal, Actions rapides et Voix, et en haut à droite *Rétracter en pilule* et *Tableau de bord*. Entrée dans le champ déploie la pilule sur la réponse.
- **Sens d'ouverture intelligent** : vers le bas dans la moitié haute de l'écran, vers le haut dans la moitié basse (près du Dock) ; jamais hors de l'écran. Transition de 0,25 s, la barre reste en place.
- **Où vous voulez** : glissée par son fond, aimantée aux bords et aux coins (18 pt), position retenue **par écran**. Clic droit : *Toujours au premier plan* ou *Passer derrière les fenêtres agrandies*, *Rétracter quand on clique en dehors*, *Recentrer*.
- **Recherche unifiée** : pendant la frappe, une étiquette annonce ce que fera Entrée — *Météo*, *Courrier*, *Maison*, *Musique*, *Stockage*, *Tâches*, *Focus*, *Outil*, *Terminal*, *IA ✦* ou *Discuter*. L'action locale s'exécute et son résultat s'affiche dans le tiroir ; une question libre (ou précédée de `?`) part dans la conversation, avec l'IA en renfort si elle est activée — sinon BUD répond lui-même.
- **Raccourcis** : en mode pilule, ⌘⌥K donne le focus au champ, ⌘⌥V déploie et dicte. Les notifications de BUD s'affichent dans la pilule.
- **Léger** : l'avatar ne s'anime qu'à 20 images/s et seulement quand la pilule est visible ; la surveillance des clics extérieurs n'existe que pendant qu'elle est déployée ; le tableau de bord se range quand on le replie.

## 26.24 — Automatisations dans le Flux

Le Flux a deux visages : **Agents** (le graphe Sources → Agents → BUDs, inchangé) et **Automatisations**. Chaque automatisation est une chaîne de trois nœuds reliés par des courbes : **déclencheur** (horloge ou éclair, point vert si active) → **condition** (pointillée s'il n'y en a pas) → **action** (cadenas si elle passe par votre validation).

**Déclencheurs** : à heure fixe (jours au choix), périodiquement, au réveil du Mac, au déverrouillage, à l'ouverture ou à la fermeture d'une app, à l'arrivée d'un mail prioritaire (mots-clés : urgent, important… modifiables), quand l'espace disque passe sous un seuil (une seule alerte par franchissement).

**Conditions** : en semaine, le week-end, heures de bureau, focus BUD actif ou non, batterie sous un seuil.

**Actions directes** : notification BUD, briefing vocal (météo, mails non lus, tâches et rappels du jour — chaque partie indisponible est omise, rien n'est inventé), mode travail (voix en texte seul), activer ou couper la voix, lancer un focus.

**Actions sous validation — jamais seules** : commande Terminal, scène domotique, vider la corbeille. Chaque déclenchement dépose une demande dans l'ApprovalManager (section Agents + notification) ; c'est votre clic qui exécute. Une commande que l'analyseur du Terminal refuse n'est même pas proposée ; une commande `sudo` passe par la fenêtre d'authentification de macOS.

**Gestion** : *Nouvelle automatisation* avec trois modèles (*Briefing du matin* 8 h Lun–Ven, *Alerte espace disque* 20 Go, *Mode Travail au déverrouillage* aux heures de bureau) ou *Personnalisée…* ; clic sur un nœud pour modifier ; interrupteur par règle ; *Tester maintenant* (condition ignorée, validation toujours exigée) ; historique en pastilles — *Exécuté*, *En attente d'approbation*, *Rejeté*, *Échec* — détaillé dans le menu « … » (dupliquer, supprimer). Délai minimal entre deux déclenchements réglable.

**Léger** : un seul minuteur réglé sur la prochaine échéance, avec tolérance ; événements système par notification ; disque lu toutes les dix minutes et seulement si une règle le demande ; une échéance manquée pendant la veille est rattrapée au réveil si elle date de moins d'une heure. L'animation du graphe des agents s'arrête quand il est masqué. Règles enregistrées dans `automations.json` (dossier de support de BUD).

## 26.23 — L'IA en renfort (facultative)

BUD continue de répondre lui-même à tout ce qu'il sait faire. Nouveau : *Réglages → IA…* permet d'activer un service d'IA qui prend le relais **uniquement** pour les questions libres qu'il ne comprend pas (« explique-moi… », « aide-moi à formuler… »), ou sur demande : « demande à l'IA : … », « /ia … », « ? … ».

- **Deux familles de services** : Claude (Anthropic, avec votre clé d'API ; modèle par défaut `claude-haiku-5-5`), ou tout service **compatible OpenAI** — OpenAI, Mistral…, ou **Ollama / LM Studio sur votre Mac**, sans clé, sans que rien ne sorte de la machine (`http://localhost:11434/v1` par défaut).
- **La clé** se colle dans BUD, part au trousseau (`fr.lahbib.bud.ai`, cet appareil, Mac déverrouillé), et le champ se vide aussitôt. Jamais sur disque ni dans le chat. Elle s'affiche masquée (••••3f9a) et se supprime d'un clic.
- **Ce qui est envoyé** : la question, les échanges précédents *avec l'IA* (8 messages au plus), votre prénom et le tu/vous. Ni vos mails, ni vos fichiers, ni les réponses locales de BUD. Vos goûts et souvenirs seulement si vous cochez « Partager ce que BUD sait de moi ». « Oublier l'échange » efface le fil.
- **Pas de clé en clair** : une adresse en `http://` n'est acceptée que vers ce Mac.
- **La réponse** s'affiche dans une bulle marquée ✦, en style BUD (court, sans Markdown, honnête), et se lit à voix haute comme les autres. Un échec dit sa vraie raison : clé refusée, quota, modèle introuvable, service surchargé, réseau.
- **L'IA parle, elle n'agit pas** : les actions restent celles de BUD, avec leurs validations ; elle suggère la phrase à lui dire.
- *Tester* vérifie la configuration par une vraie question.

## 26.22 — BUD apprend à vous connaître

**Il connaît son nom.** « Comment tu t'appelles ? », « qui es-tu ? », « Bud ? » — et on peut l'interpeller : « Bud, quel temps fait-il ? » comprend la demande sans le prénom. À la question « tu es une IA ? », il répond franchement : un compagnon local, pas un modèle de langage connecté.

**Il apprend ce que vous lui dites de vous**, et seulement cela : prénom (« je m'appelle… », ou en réponse quand il le demande, une seule fois), tutoiement (« tutoie-moi ») ou vouvoiement, ville (« j'habite à Lyon » → il propose d'y régler la météo), anniversaire (il vous le souhaite le jour venu), métier, goûts (« j'aime le jazz », « je déteste le froid »), préférés (« ma couleur préférée est le bleu »), proches et animaux (« mon chien s'appelle Rex »), et tout ce que vous lui demandez de retenir (« retiens que… »). « Que sais-tu de moi ? » récapitule ; « oublie tout ce que tu sais de moi » efface, après confirmation. Tout reste sur le Mac (persona.json, lisible par vous seul).

**Il a du cœur.** Un merci le rend content (et fier quand c'est « merci beaucoup ») ; un compliment le rend fier ; un reproche le rend triste, et il demande ce qu'il aurait dû faire. Il demande comment vous allez, comprend « bien, et toi ? », compatit quand vous êtes fatigué ou stressé et propose une pause ou de lister vos tâches. Il rit avec vous, s'excuse, dit bonne nuit. Son visage suit — y compris pendant qu'il parle à voix haute.

**Il varie.** Chaque situation a plusieurs tournures, jamais les deux dernières ; le prénom revient parfois, pas à chaque phrase. La salutation dépend de l'heure, de la journée (« re-bonjour »), d'une longue absence ou de votre anniversaire. Le remerciement s'accorde au sujet qu'on vient de traiter (« bonne écoute », « couvrez-vous si besoin »). Une salutation mêlée à une demande (« bonsoir, quel temps fait-il ? ») salue puis répond.

**Il suit le fil.** « Et demain ? » après la météo donne les prévisions ; « et la suivante ? » après la musique passe au morceau suivant. Une proposition de BUD (« je règle la météo sur Lyon ? ») se tranche d'un « oui » / « non », tapé, dit, ou cliqué sur les pilules qui l'accompagnent.

## 26.21 — Chat : plus de chevauchement, des pilules d'action nettes

**Plus de chevauchement.** La conversation s'arrête désormais 14 pt au-dessus du dock (rangée des pilules et champ de saisie), elle est découpée nettement à son cadre, et un léger fondu efface ce qui défile sous le bord bas. La dernière bulle garde une marge sous elle et n'est jamais rognée. Le texte d'une bulle ne peut plus déborder de sa zone (marge de mesure et découpe au dessin).

**Pilules d'action.** Les boutons sous les bulles (« Météo », « Mes mails », « Mes tâches », « Que sais-tu faire ? », mais aussi « Approuver », « Copier la sortie »…) deviennent des pilules dédiées : hauteur 28 pt, texte 12 pt medium, icône alignée, largeur exacte. Elles **vont à la ligne** au lieu de sortir de la bulle quand elles ne tiennent pas sur une rangée. Le message d'accueil les propose d'emblée.

**Survol.** Une transition de 0,16 s (accélération douce) fait passer la pilule du verre discret à la teinte d'accent — fond, contour, icône et texte — et revient de même à la sortie du curseur ; un appui l'assombrit légèrement. Les couleurs suivent le thème (clair, sombre, accent) sans reconstruction.

## 26.20 — Copier-coller partout, et une voix plus naturelle

**⌘C ⌘V ⌘X ⌘A ⌘Z fonctionnent dans tous les champs.** BUD est une application sans barre de menus, et n'avait jamais posé de menu principal : or dans AppKit ces raccourcis sont les équivalents clavier du menu Édition, pas une fonction des champs de texte. BUD installe désormais un menu principal invisible (Annuler, Rétablir ⇧⌘Z, Couper, Copier, Coller, Coller et adapter le style ⌥⇧⌘V, Tout sélectionner, Rechercher, Émoji et symboles, Fermer ⌘W, Quitter ⌘Q) dont les éléments visent le champ qui a le focus — chat, terminal, recherche, notes, courrier, texte d'un mail affiché. Le panneau du notch et la capture rapide relaient en plus ces raccourcis eux-mêmes, après avoir laissé leurs vues répondre (⌘A dans la liste du Courrier sélectionne toujours les messages). L'annulation est activée dans toutes les zones de texte longues. Ces raccourcis sont **réservés** : un raccourci de BUD ne peut plus les prendre, et l'écouteur des raccourcis globaux les laisse passer.

**Voix.** *Réglages → Voix de BUD…* (ou *Réglages de la voix…* dans la pastille haut-parleur du chat) : quand BUD parle, **choix de la voix** parmi les voix françaises installées, premium et améliorées en tête (ou *Automatique* : la meilleure), **débit** (0,42 – 0,58, 0,49 par défaut, plus posé que le 0,5 d'Apple) et **hauteur**, **Tester la voix**, *Par défaut*. Si seules des voix compactes sont installées, le popover indique où télécharger une voix premium. Les voix téléchargées apparaissent sans relancer BUD.

**Diction.** La réponse est confiée phrase par phrase, avec un court silence après chaque point et un plus court après deux-points : la voix respire, et le premier mot arrive plus tôt. Avant lecture, le **Markdown** est nettoyé (gras, italique, titres, citations, tableaux, listes, liens → leur texte), les **blocs de code** sont remplacés par « Voici le bloc de code demandé, il est à l'écran », les heures se disent (« 17 h 30 »).

**Interruption.** Toucher BUD, commencer à taper dans le chat, reprendre le micro, ou dire « stop » coupe la parole immédiatement.

## 26.19 — BUD vous répond à voix haute

**Synthèse vocale.** BUD lit désormais ses réponses avec la meilleure voix française installée (premium, puis améliorée, puis standard ; jamais une voix « fantaisie »). La réponse reste **toujours écrite** dans le fil ; la voix en lit une version faite pour l'oreille — sans puces, symboles, adresses ni chemins, « ° » et « % » dits en toutes lettres — et s'arrête après quelques phrases quand le détail est une liste (« le détail est à l'écran »). Trois modes, depuis la nouvelle pastille haut-parleur du chat ou l'interrupteur *Réponses vocales* des réglages : **Texte seul**, **Voix quand je vous parle** (par défaut : dictée ou « Hey Bud ») et **Voix pour toutes les réponses**. Débit réglable, exemple à écouter. « Stop », « chut » ou un clic sur le micro coupent la parole aussitôt.

**Le visage suit l'échange.** Attentif pendant l'écoute, songeur pendant la réflexion, et pendant la parole la bouche s'ouvre **au rythme des mots réellement prononcés** (la synthèse annonce chaque mot), puis BUD revient au repos.

**Léger.** Le moteur audio de la dictée n'existe plus que pendant une écoute (il était gardé en mémoire en permanence) ; le synthétiseur est libéré vingt secondes après la dernière phrase. Pendant que BUD parle, l'écoute « Hey Bud » est suspendue : le micro n'entend pas le haut-parleur.

**Micro absent ou refusé.** Sans micro (Mac mini), ou si le micro ou la reconnaissance vocale sont refusés, le bouton se **barre** et son infobulle dit pourquoi et où le réactiver — sans alerte bloquante. Brancher ou débrancher un micro met le bouton à jour ; un micro débranché en pleine écoute arrête l'écoute proprement.

**Routeur d'intentions.** Les phrases sont classées par domaine — météo, focus, tâches et rappels, courrier, réglages, musique, maison, stockage — par un score plutôt que par l'ordre d'une chaîne de « si » (« rappelle-moi de répondre au message de Paul à 18 h » crée enfin un rappel au lieu d'ouvrir le courrier). Nouveau : **prévisions** (« et demain ? »), **tâches** (« ajoute une tâche : acheter du pain », « mes tâches », « marque la tâche courses comme terminée »), **ce qui joue** (« quel est ce morceau ? »), **pause / reprise** franches (« pause » ne relance plus un lecteur arrêté), **état de la maison** (volets ouverts, températures et consignes, prises, scènes, ponts en échec), **réglages de la voix** (« coupe la voix », « active la voix », « parle plus lentement »), **désinstaller une app**. Ce qui n'est pas compris reçoit une réponse courte avec quatre boutons utiles.

## 26.18 — Actions rapides

La rangée de suggestions du chat débordait : la dernière pastille finissait coupée au bord (« Q… »). Elle est remplacée par une seule pilule **Actions rapides** (éclair), à côté d'*Outils* et de *Terminal* : un clic ouvre la liste — Mes mails, Météo, Batterie, Espace disque, Capture la fenêtre, Focus de 25 minutes, Mes rappels, un calcul, Que sais-tu faire ? —, chaque entrée avec son icône. Choisir une action envoie sa phrase comme si on l'avait tapée : même chemin, mêmes confirmations. La rangée ne compte plus que trois pilules, qui tiennent à toutes les largeurs, et la liste peut s'allonger sans rien pousser.

## 26.17 — Le terminal s'ouvre

Le terminal de la 26.16 ne s'utilisait qu'en commençant un message par `$` : rien, dans le chat, ne permettait de l'**ouvrir**, et « terminal » tombait sur l'aide générale.

- Un bouton **Terminal** suit désormais la pilule Outils, sous le fil du chat.
- « terminal », « ouvre le terminal », « mode terminal », « console », ou `$` / `/terminal` seuls l'ouvrent aussi.
- En **mode Terminal**, chaque ligne envoyée est une commande, sans `$` à taper ; le champ passe en police à chasse fixe et l'invite montre le dossier courant (elle suit les `cd`). Les suggestions s'effacent le temps du mode.
- **`exit`** (ou `quit`), **Échap** dans le champ, ou le bouton *Quitter le terminal* referment le mode.

Les règles de sécurité ne changent pas : lecture seule exécutée tout de suite, tout le reste sur carte *Approuver / Rejeter*, `sudo` par la fenêtre d'authentification de macOS, destructions massives refusées.

## 26.16 — Un terminal dans le chat, sous votre contrôle

Tapez **`$ commande`** (ou `/sh commande`) dans le chat. Avant toute exécution, BUD lit la commande comme un shell la lirait — guillemets, tubes `|`, enchaînements `;` `&&` `||`, redirections `>`, substitutions `$(…)` — et la classe :

- **Sûre** — lecture seule, programmes connus (`ls`, `cat`, `grep`, `du`, `df`, `ps`, `git status`, `diskutil list`, `defaults read`…) : exécutée tout de suite.
- **À valider** — elle supprime (`rm`, sans Corbeille), déplace, écrit un fichier (redirection), modifie des droits, arrête des processus, installe, touche au réseau ou au système, ou contient ce que BUD ne peut pas analyser d'avance (`$(…)`, `xargs`, `eval`, un programme inconnu) : une **carte de validation** montre la commande exacte, le dossier courant et chaque risque relevé, avec **Approuver** et **Rejeter**. Une carte ne sert qu'une fois.
- **Administrateur** — `sudo commande` : seule une approbation explicite, puis la **fenêtre d'authentification de macOS**, l'exécutent avec les privilèges. BUD ne voit jamais le mot de passe ; une élévation annulée n'exécute rien. Options de `sudo`, `su`, `doas` et `sudo` au milieu d'une commande composée sont refusés.
- **Refusée** — jamais exécutée, même approuvée : suppression récursive de la racine, du dossier personnel ou du système, bombe de processus, `mkfs`, `dd` vers un disque, écriture brute sur `/dev/disk`, `csrutil`, `nvram`, script téléchargé ou décodé puis exécuté (`curl … | sh`), `chmod 777 /`, `diskutil erase…`.

**L'exécution est confinée** : `zsh -f` (aucun fichier de démarrage), environnement réduit, **sans entrée standard** (rien ne peut attendre un mot de passe en silence), délai maximal de 2 minutes, sortie plafonnée à 512 Ko. stdout et stderr s'affichent **en direct** dans une bulle à chasse fixe, avec **Arrêter** (SIGTERM, puis SIGKILL) ; à la fin, le code de sortie, la durée et **Copier la sortie**. `cd` change le dossier courant du terminal de BUD. Chaque commande et la décision prise sont consignées dans `terminal.log` — jamais la sortie.

BUDs travaille pendant l'exécution, puis il est content ou déçu selon le code de sortie.

## 26.15 — Musique, redessinée

L'onglet **Musique** se lit d'un coup d'œil, sans rien de coupé ni de superposé.

- **Plus de chevauchement en bas.** Le message (« Lancez un morceau dans Musique », ou la raison d'un obstacle) était posé sur la même hauteur que les boutons du bas et se faisait recouvrir ; le bouton d'autorisation mordait sur un curseur. Le message a maintenant sa propre place, sur deux lignes au plus, entre les volumes et les actions.
- **Les volumes en pilules.** « Volume du Mac » et « Volume de Musique » occupaient quatre lignes. Ce sont désormais deux pilules côte à côte, **Mac** et **Musique** : la capsule se remplit jusqu'au niveau, l'icône du haut-parleur suit le niveau (et **coupe ou rétablit le son du Mac** d'un clic), la valeur s'affiche à droite (« 45 % », « coupé », « n/d » si le niveau est inconnu). Réglage au clic, au glisser, à la molette ou aux flèches du clavier ; accessibles à VoiceOver comme curseurs.
- **Une seule rangée de lecture**, centrée et alignée sur son milieu : aléatoire · −15 s · précédent · **lecture / pause** (plus large, à la couleur d'accent) · suivant · +15 s · arrêt · répétition. Aléatoire et répétition prennent la couleur d'accent quand ils sont actifs ; le mode de répétition se lit à l'icône (répéter tout / ce titre) et en info-bulle — plus de libellé « Répéter ce titre » trop long pour son bouton.
- **La carte en lecture** gagne une pochette de 96 pt.
- **Les actions du bas** — Ouvrir Musique, Actualiser, et *Autoriser l'automatisation* quand elle manque — sont des pilules à la largeur de leur libellé, centrées.

## 26.14 — Une seule file d'approbations

Les demandes de validation ne restent plus enfermées dans le nœud qui les a émises : **ApprovalManager** les centralise, et la section **Agents** les montre toutes, avec de quoi trancher.

### La file
- **Agents du Flux** — dès qu'un nœud attend une approbation, sa demande entre dans la file avec ses éléments réels à cocher : *Nettoyage & Rangement* (fichiers, Bureau, applications dormantes) et désormais *Cybersécurité*, dont les messages signalés deviennent une demande « Mettre en indésirables » (seuls les dangereux d'expéditeurs inconnus sont pré-cochés ; un proche ne l'est jamais). La demande quitte la file dès qu'elle est tranchée, ici ou dans le Flux.
- **Désinstallations** — une application analysée dans l'onglet Nettoyage entre dans la file avec ses éléments, cochés comme dans sa fiche. Validée depuis Agents, la fiche se ferme ; *Refuser* dans la fiche la retire de la file.
- **Agents IA externes** — les demandes `bud-ask` y sont toujours, avec leur affichage dans le notch.

La file ne fabrique rien : elle reflète l'état réel des agents et des fichiers déposés. Aucune demande sans éléments réellement relevés n'y entre.

### La section Agents
Chaque demande montre sa source et son heure, son message, ses éléments (case, nom, détail, taille), et **Valider** (avec une dernière confirmation qui nomme ce qui part), **Refuser**, **Tout cocher**, **Voir dans le Flux**. Valider exécute la vraie opération sous le nœud concerné : BUDs au travail, puis le résultat réel sur le nœud et dans BUDs. Une exécution partielle peut laisser une demande ouverte (des messages restent à décider) : elle reste dans la file, mise à jour. *Tout refuser* ne touche à rien.

### Notifications
Une nouvelle demande d'un agent du Flux est annoncée (coucou dans le notch, notification si activée) et compte dans les badges de la section Agents, du notch et du menu ; une demande externe s'affiche comme avant dans le notch, Autoriser / Refuser.

## 26.13 — Le détail derrière les cartes

### Cybersécurité : trois cartes, cliquables
L'agent rend désormais exactement trois cartes — **Niveau de risque**, **Expéditeurs**, **Domaines** — et chacune s'ouvre d'un clic (survol souligné, curseur main, chevron) sur un **popover vitré** qui montre ce qui a réellement été relevé au dernier passage :
- **Niveau de risque** — chaque message signalé (niveau et score, expéditeur complet, objet, chaque raison avec son poids, pièces jointes) avec **Voir dans Courrier**, **Marquer sain**, **Bloquer**, **Supprimer** (avec confirmation) ; chaque lien à risque, son adresse en **texte sélectionnable jamais cliquable**, sa vraie destination s'il est raccourci, ses raisons, **Copier l'adresse** et **Voir le message** ; les vérifications en ligne (Safe Browsing, VirusTotal) si des clés sont enregistrées.
- **Expéditeurs** — l'adresse complète, le nom affiché, **connu ou inconnu** et pourquoi (Contacts, envois, historique, vos choix), le pire score de ses messages, **Ajouter à la confiance** (adresse ou domaine) et **Bloquer**.
- **Domaines** — le domaine **en entier**, ses **sous-domaines** relevés, le score et son **détail raison par raison** (+points), et où il a été vu (liens, expéditeurs).

Le popover ne se ferme que par son bouton ou Échap : une confirmation de suppression ne l'escamote pas. Ses décisions restent listées en tête (« Vos décisions »).

### Réel, et répercuté partout
Bloquer et Supprimer agissent sur le compte, sous le nœud **Cybersécurité** du Flux : BUDs au travail, puis content ou déçu selon la réponse du serveur. Ensuite les constats sont mis à jour, les trois cartes et le nœud se recalculent (compteurs, « À approuver » ou non), le **Courrier** retire les messages déplacés et relit les verdicts. Un refus du serveur s'affiche en « ✕ Échec : » avec sa raison, sans rien retenir. Les poids de chaque raison sont désormais gardés par l'analyse, pour détailler les scores.

### Flux sans barre ni coupure
- Les cartes de résultat ne défilent plus : elles se rangent sur la hauteur disponible, en autant de colonnes qu'il faut.
- Le canevas Sources → Agents → BUDs n'a plus de barre de défilement.
- Le champ de saisie de l'inspecteur devient une **pilule** ; si les boutons d'un agent ne tiennent pas à côté, ils passent en icône seule (libellé en info-bulle) plutôt que de déborder à droite.
- Aucun bouton de démonstration ni de simulation n'existe dans BUD.

## 26.12 — Tout sélectionner

Dans le **Courrier**, le mode *Sélection* gagne **Tout sélectionner** : un clic coche tous les messages de l'onglet affiché (Tous, Principal, Transactions, Mises à jour ou Promotions), un second clic — devenu *Tout désélectionner* — les décoche. **⌘A** fait la même chose depuis la boîte (hors champ de texte), en entrant dans le mode sélection si besoin. La barre d'état compte la sélection et précise quand elle couvre tout l'onglet ; *Supprimer* agit ensuite sur l'ensemble coché, avec la suppression immédiate de la 26.7 : en cas de refus du serveur, tout revient à sa place avec l'erreur réelle.

## 26.11 — Vous décidez

Deux agents essentiels passent sous une règle stricte : **aucune action destructive sans votre validation**.

### Cybersécurité : signaler, informer, puis vous laisser choisir
- L'agent analyse réellement les messages (authentification SPF/DKIM/DMARC, liens et leurs destinations, domaines, sosies de marques, pièces jointes) et **ne bloque ni ne supprime rien de lui-même**.
- Pour chaque message signalé, il dit **ce qu'il sait de l'expéditeur** : présent dans vos **Contacts** (avec votre autorisation), personne à qui **vous avez déjà écrit** (destinataires de vos derniers envois, relus dans le dossier Envoyés du compte), **messages déjà reçus** de cette adresse, **domaine déjà connu** (hors messageries grand public), et vos propres décisions. Une source illisible (Contacts refusés, Envoyés injoignable) est dite, pas devinée.
- La fiche **« Messages signalés — votre décision »** (bouton *Analyser* du Courrier, ou *Décider* dans le Flux) propose pour chacun :
  - **Marquer sain** — cette fois seulement, ou en faisant confiance à l'adresse ou à tout le domaine. Une confiance n'est appliquée que si l'envoi est **authentifié** : une adresse se falsifie, et usurper un proche est précisément le piège.
  - **Bloquer** — l'adresse ou le domaine : ses messages présents dans la boîte partent dans les **indésirables du compte** (sur le serveur), et le blocage est retenu. Les messages futurs d'un expéditeur bloqué sont **signalés**, jamais déplacés sans vous.
  - **Supprimer** — après confirmation, à la corbeille du compte.
- Si le serveur refuse, rien n'est retenu ni annoncé : « ✕ Échec : » suivi de sa réponse, BUDs déçu.
- *Confiance & blocages…* (dans le Flux) liste vos décisions et permet d'en retirer une.

### Nettoyage & Rangement : désinstaller proprement
- **Désinstaller une app…** (onglet Nettoyage, ou dans le Flux) : on choisit n'importe quelle application. Les applications de macOS, d'Apple et BUD lui-même sont refusées, raison à l'appui.
- BUD cherche ce qu'elle a laissé, **seulement ce qui existe** : Application Support, Preferences (et ByHost), Caches, Logs, Saved Application State, HTTPStorages, WebKit, Cookies, Containers, Group Containers, Application Scripts, LaunchAgents, rapports de plantage ; et dans la bibliothèque du système, agents et démons de lancement, outils privilégiés, Application Support.
- La fiche montre le nom, la version, l'identifiant, la **taille réelle** de chaque élément et le total, avec des **cases à cocher** : ce qui correspond par identifiant est coché, ce qui ne correspond que par le nom ne l'est pas. Si l'app est **ouverte**, la fiche le dit et propose de la **quitter** proprement ; tant qu'elle tourne, rien ne part.
- Après une dernière confirmation listant les éléments, tout part à la **Corbeille par le Finder**, qui demande lui-même le mot de passe administrateur pour les éléments du système. Bilan réel : espace libéré, éléments traités, et chaque échec avec sa vraie raison (droits insuffisants, fichier verrouillé, mot de passe refusé).

### BUDs et le Flux
Les analyses et chaque action validée tournent sous le nœud **Cybersécurité** ou **Nettoyage & Rangement** : BUDs au travail pendant, puis content, contrarié (échec partiel) ou déçu selon le résultat réel. Un passage de Cybersécurité qui trouve des messages signalés laisse son nœud **« À approuver »**, avec le bouton *Décider · n*.

## 26.10 — Tâches & notes

Les onglets **Rappels** et **Notes** n'en font plus qu'un : **Tâches & notes**. Une tâche peut porter une **alarme** — elle sonne alors dans le notch, exactement comme un rappel —, une **note**, un **statut** (À faire, En cours, Terminé) et une **tâche parente**. Cinq vues, gardées d'une ouverture à l'autre :

- **Liste** — par échéance : en retard, aujourd'hui, à venir, sans échéance, terminées. Le rond termine ou rouvre ; un clic ouvre la fiche.
- **Grille** — des cartes, la note en aperçu sur trois lignes.
- **Kanban** — trois colonnes ; on **glisse** une carte d'une colonne à l'autre pour changer son statut, « + » en tête de colonne pour en créer une.
- **Organigramme** — l'arbre des tâches et sous-tâches, traits en coude ; on glisse une tâche **sur une autre** pour l'y rattacher, sur le fond pour la remettre à la racine (les boucles sont refusées) ; « + » au survol d'un nœud crée une sous-tâche.
- **Notes** — le bloc-notes d'avant, intact : sauvegarde à chaque frappe, Copier, Markdown, Effacer.

La saisie rapide comprend toujours l'heure : « Appeler le plombier demain 10h » pose une tâche avec alarme ; sans heure, c'est une tâche simple. La fiche d'une tâche règle titre, note, statut, alarme (date, heure, répétition) et parent.

**Rien n'est perdu.** Les rappels existants se relisent tels quels depuis `reminders.json`, comme des tâches avec alarme ; le texte des notes reste le même. Un rappel validé dans le notch (« Terminé ») passe désormais dans la colonne **Terminé** au lieu de disparaître ; un rappel répété repart à sa prochaine date. Les raccourcis et commandes qui ouvraient l'onglet Notes ouvrent la vue Notes.

## 26.9 — Ce que la maison annonce

### Pourquoi BUD ne lit pas l'app Maison
Sur macOS, l'accès aux domiciles, pièces et accessoires de l'app Maison (`HMHomeManager`) n'existe que pour une app **Mac Catalyst** portant l'**entitlement HomeKit**, délivré avec un profil de provisionnement Apple (programme développeur). BUD est une app AppKit signée ad hoc : l'API lui est fermée, et aucun contournement ne serait honnête. Même ouverte, elle ne donnerait **ni** le jeton local TaHoma, **ni** l'AppKey Aqara, **ni** l'adresse RTSP de la G3, **ni** l'accès Netatmo : HomeKit expose des noms, des pièces et des états, jamais les secrets des ponts tiers.

### Ce que BUD lit à la place, pour de vrai
« **Détecter sur le réseau** », dans la feuille *Ajouter un pont* : BUD écoute pendant cinq secondes les annonces Bonjour que chaque accessoire HomeKit publie lui-même (`_hap._tcp` : nom, modèle, catégorie, appairé ou non) et celles des box TaHoma en mode développeur (`_kizboxdev._tcp` : PIN), puis résout leur adresse IP. La liste propose, pour chaque appareil reconnu, le pont BUD qui le pilote :
- **TaHoma** : nom, PIN et adresse pré-remplis depuis l'annonce ; reste le jeton local.
- **Caméra G3** : l'adresse IP est rappelée dans le champ RTSP ; l'adresse complète, avec ses identifiants, ne s'annonce pas — elle se copie depuis Aqara Home.
- **Hub Aqara**, **Netatmo** : le nom ; leurs clés passent par leurs portails, et la feuille le dit.

Rien n'est deviné : un appareil qui n'est pas reconnu est marqué « pas de pont BUD ». Un refus « Réseau local » de macOS 15 s'affiche en « ✕ Échec » avec le chemin du réglage ; un réseau muet le dit aussi, sans faux succès.

### BUDs et le Flux
La recherche tourne sous le nœud **Météo & Maison** du Flux : BUDs au travail, puis content (annonces trouvées, cartes « Annonces » et « Ponts BUD »), neutre (rien d'annoncé) ou déçu (erreur réelle). `_hap._tcp` rejoint les services Bonjour déclarés par BUD.

## 26.8 — Un seul dépôt, cinq actions

### BUD ne se replie plus quand on saisit un fichier
Un clic hors de BUD refermait le panneau ouvert — y compris le clic qui, dans le Finder, commence le glisser d'un fichier. Impossible donc de déposer sur le Flux. Désormais BUD suit ce clic : relâché aussitôt, c'est un clic et il se replie ; bouton tenu avec des fichiers dans le presse-papiers de glisser, c'est un glisser, et BUD reste ouvert jusqu'au dépôt.

### Une zone de dépôt, partout
Glisser des fichiers sur BUD — replié, en aperçu, ou ouvert sur n'importe quel onglet — fait apparaître cinq tuiles : **Ranger**, **Texte (OCR)**, **Fusionner**, **Compresser**, **Vers le Flux**. On lâche sur celle qu'on veut. Lâcher ailleurs applique l'**action par défaut**, réglée dans l'onglet Rangement et signalée par « ★ par défaut ». Une tuile qui ne s'applique pas est grisée avec sa raison (« PDF ou images », « 2 PDF minimum ») ; si l'action par défaut ne s'applique pas, le rangement prend le relais et la barre d'état le dit. Le Flux et le chat ne reçoivent plus de dépôt chacun de leur côté : c'est la même zone pour tout. « Fichiers… » et « Choisir… » restent pour choisir des fichiers à la main.

### Réel, et visible dans le Flux
- **Ranger** déplace vraiment les fichiers dans le dossier de rangement, hors du fil principal, sous le nœud **Nettoyage & Rangement** du Flux (« En cours », avancement fichier par fichier). Résultat : ✓ et BUDs content ; échecs partiels en « Alerte » ; aucun fichier déplacé, « ✕ » avec la vraie raison (permission refusée, disque…) et BUDs déçu. Les cartes du résultat donnent le compte par catégorie et le premier échec.
- **OCR, Fusionner, Compresser** passent par l'agent **Fichiers, PDF & OCR** : nœud en cours, BUDs au travail, puis le vrai résultat ; le fichier produit est montré dans le Finder.
- **Vers le Flux** confie les fichiers à l'agent et ouvre le Flux sur lui, pour choisir l'opération sur place.
- La source **Fichiers déposés** alimente désormais les deux agents.

## 26.7 — Le courrier se lit sur place

### Lecture intégrée
Un message s'ouvre **dans l'onglet Courrier**, plus dans une fenêtre à part qui se perdait derrière BUD. Déplié, il prend la place de la liste ; le chevron le **replie** sur son en-tête et la liste revient au-dessus ; la croix ou Échap le **ferme**. Dans l'en-tête : expéditeur, objet, date, verdict, et selon le message « Images » (message signalé), « Se désabonner », « Isoler ». Pièces jointes en pilules sous l'en-tête. Le contenu est le même rendu complet que la 26.4 : HTML, jeu de caractères, images. Le panneau de réponse vocale (« réponds au mail de… ») garde sa fenêtre de rédaction.

### Suppression sans attente, sans faux succès
Au clic sur **Supprimer** — un message, ou tous ceux qui sont cochés —, ils quittent la liste tout de suite et le compteur de non-lus suit ; la commande IMAP part en fond, en une seule fois. Si le serveur refuse ou que la connexion tombe, ils **reviennent à leur place** et la barre d'état dit « ✕ Échec : » suivi de l'erreur réelle, BUDs déçu. Le succès ne s'annonce qu'à la réponse du serveur. Un relevé qui arrive entre-temps ne les fait pas réapparaître : ils restent masqués jusqu'à ce que le serveur ne les rende plus. Le balayage garde sa confirmation (un geste involontaire est vite fait) ; le bouton, choisi exprès, n'en demande plus.

### Pilules et boutons selon le contexte
Destinataire et Objet deviennent des **pilules** avec icône, à la hauteur des boutons. Chaque bouton prend la largeur de son libellé — fini « Supprim… ». Et les boutons suivent le mode : dans la **Boîte**, Répondre et Supprimer à gauche, Analyser, Actualiser et Compte à droite ; dans **Rédiger**, Envoyer (mis en avant) et Ouvrir dans Mail, Compte à droite. Le « Envoyer » vert au-dessus de la liste ne disait pas ce qu'il enverrait.

### BUDs et le Flux
Pendant chaque opération réseau réelle du courrier — ouverture d'un message, suppression, isolement, envoi, Actualiser — BUDs passe **au travail**, sur le bureau et dans le nœud BUDs du Flux ; puis **content** ou **déçu** selon la réponse réelle. Les échecs d'envoi et d'isolement s'affichent aussi en « ✕ Échec : … ».

## 26.6 — Les autorisations tiennent d'une version à l'autre

BUD est signé « ad hoc » (sans certificat Apple payant). Une telle signature désigne l'application par l'empreinte exacte de son binaire : pour macOS, chaque version était une **autre** application. D'où, après chaque mise à jour, le mot de passe de session demandé pour `fr.lahbib.bud.gmail` et `fr.lahbib.bud.home`, et l'enregistrement de l'écran refusé alors que BUD restait coché dans les réglages.

La signature porte désormais une exigence fixe — l'identifiant du paquet, `local.lahbib.bud.assistant.monterey` — à la compilation comme au remplacement par la mise à jour intégrée, et la CI refuse de publier un paquet qui ne la porte pas. **Une dernière fois** après l'installation de la 26.6 : « Toujours autoriser » sur chaque demande du trousseau, et dans Enregistrement de l'écran, retirer BUD avec « − » puis le rajouter. Ensuite, les versions suivantes gardent ces accords.

Le message du chat sur la capture d'écran le dit maintenant : une coche présente peut appartenir à une version précédente.

## 26.5 — La mise à jour retrouve son archive

**« Cette version ne fournit pas d'archive installable. »** Une installation qui avait gardé dans ses réglages l'ancien canal de BUD — le fichier `version.json` du dépôt — y lisait l'adresse du disque `.dmg`, faite pour les très vieilles versions qui ne savent qu'ouvrir le navigateur. Le bouton « Mettre à jour » attend l'archive `.zip`, et s'arrêtait là.

- Cet ancien canal est désormais oublié au démarrage : BUD revient à l'API des releases, qui donne l'archive et son empreinte SHA-256.
- Un canal personnalisé qui annonce une version sans archive `.zip` n'arrête plus rien : BUD va chercher l'archive et l'empreinte dans la release de cette version.
- `version.json` pointe maintenant vers l'archive `.zip`, pour que les versions déjà installées puissent se mettre à jour sans rien toucher.

## 26.4 — Le courrier tel qu'il a été écrit

### Courrier

**Les accents réparés.** Le quoted-printable était décodé caractère par caractère : « =C3=A9 » devenait « Ã© ». Il est désormais décodé octet par octet, puis lu dans le jeu de caractères déclaré (UTF-8, ISO-8859-1 lu en Windows-1252, et les autres) — dans le corps comme dans les objets encodés.

**Le message entier, mis en page.** Le lecteur ne montrait que les 8 premiers Ko de la première section, débarrassés de leurs balises : d'où les symboles et les morceaux de code au milieu du texte. BUD rapatrie maintenant le message complet en octets (jusqu'à 6 Mo), le découpe selon sa structure MIME, décode chaque partie et préfère la version HTML. Celle-ci s'affiche dans une vue web **sans JavaScript, sans cookies**, sous une politique de sécurité stricte : scripts, cadres, formulaires et gestionnaires d'événements retirés. Un courriel trop large est réduit à la largeur du panneau au lieu de défiler de côté.

**Les images.** Les images intégrées (`cid:`) sont remplacées par leurs données, les images jointes s'affichent sous le message, les images distantes se chargent. Sauf pour un message signalé : une image distante est aussi un accusé de lecture, elle reste bloquée jusqu'au bouton « Afficher les images ». Un lien d'un message signalé demande confirmation avant de s'ouvrir.

**Une fenêtre lisible et à la bonne taille.** Le panneau prenait le fond clair du système alors que ses textes sont dessinés pour le thème de BUD : blanc sur blanc. Il suit maintenant le thème de BUD, avec son verre en fond, et prend 760 points de large sur presque toute la hauteur de l'écran.

**Plus rapide.** Les huit premiers messages de la boîte sont préparés en fond, sur une seule connexion, et gardés en mémoire : les ouvrir est instantané. Chaque ligne de la liste calcule une fois son aperçu, sa date et ses initiales, au lieu de le refaire à chaque survol. Les aperçus perdent les entités HTML (« &#233; ») et les caractères invisibles des envois en masse.

### Flux

**Plus rien de tronqué.** Nœuds resserrés : les sept sources et les quatre agents tiennent sans défilement. Le badge d'état monte sur la ligne du nom, la phrase de résultat prend toute la largeur du nœud, et le survol la montre en entier. Les cartes du bas passent en grille : plus de barre de défilement par-dessus leur texte, plus de titres coupés.

## 26.3 — La maison en volume

### Maison : trois façons de la voir

Un sélecteur en tête du panneau : **Natif** (la grille de tuiles, inchangée), **Homekits** (le plan vu de dessus, à la manière du « Plan 2D » de Ma maison) et **3D**. Le choix est gardé d'une ouverture à l'autre.

**La 3D, en SceneKit.** Sols de pièces, murs de verre fumé à liseré lumineux, socle sombre accordé au verre de BUD. Lumière ambiante bleutée et soleil doux, sans ombres portées. Orbite à inertie, zoom, angle vertical borné. La scène ne se redessine qu'au mouvement : immobile, elle ne coûte rien. SceneKit ne se charge qu'au premier passage en 3D.

**Rien de simulé.** Tout ce qui bouge vient de `SmartHomeHub` :
- un volet descend jusqu'à sa **vraie** position (animation de 0,9 s) ; position inconnue ou pont en échec, le tablier reste relevé et grisé ;
- une prise vraiment allumée allume un halo chaud ;
- le sol d'une pièce chauffe quand Netatmo dit qu'il chauffe, et rougit quand le pont de la pièce est en échec ;
- un contact ouvert dessine un anneau orange.

**Des pastilles comme dans Ma maison.** Verre sombre, icône de la pièce, nom, résumé et point d'état : « 19,4° → 20° », « 2 volets · 60 % », « Ouvert », « Prise allumée »… Seulement des valeurs remontées par les ponts : « ✕ Échec » (avec la raison au survol) quand le pont ne répond pas, « Non connecté » pour un appareil injoignable, « Aucun appareil » sinon. Elles suivent la caméra et s'écartent quand elles se chevauchent.

**Toucher une pièce** (pastille, sol ou plan) ouvre un tiroir avec ses vraies tuiles — les mêmes qu'en Natif, donc les mêmes commandes, BUDs au travail puis content ou triste selon la réponse, et le Flux mis à jour.

**Votre plan.** Bouton d'import : l'export JSON de Ma maison. BUD n'en garde que la géométrie — pièces, niveaux, hauteur des murs, fenêtres (celles marquées « volet » d'abord) — et ignore les appareils et états de l'export, qui sont simulés. Gardé dans `house-plan.json`. Sans plan, les pièces des ponts sont rangées sur une grille, et l'écran le dit. Les appareils sont placés par le nom de leur pièce ; ceux qui ne trouvent pas la leur sont comptés « hors plan ». Plusieurs niveaux : un sélecteur RDC / Étage.

### Corrigé

Un pont qui ne répond pas ne laisse plus ses dernières valeurs passer pour actuelles : les tuiles affichent « ✕ échec, dernière valeur » en rouge.

## 26.2 — Météo en bento, Maison en direct

*La 26.1 contenait déjà tout ceci, publiée sans ses notes ; la 26.2 les ajoute et cale le ciel au premier affichage.*

### Météo

**Une carte bento compacte.** La grande carte porte la ville, la température en grande typographie fine, le ciel en mots, minimum et maximum. Trois micro-tuiles à côté : vent (vitesse, rafales, flèche de direction), humidité (et ressenti), UV et pluie (indice, niveau, probabilité sous trois heures). Dessous, la courbe des 24 heures — Catmull-Rom vers Bézier, dégradé sous la courbe, pluie en petites barres bleues, point lumineux à la minute présente, lecture au survol — et cinq jours en barres de plage thermique.

**Le ciel en calques Core Animation.** Dégradé selon le ciel et le jour, halo de soleil ou de lune qui respire, brume qui dérive, `CAEmitterLayer` pour la pluie, la neige et les étoiles, éclair d'orage en animation d'opacité. Plus de redessin trente fois par seconde : le serveur de fenêtres anime seul.

**Des villes qu'on choisit.** Suggestions Open-Meteo au fil de la frappe (300 ms après la dernière touche, les réponses périmées ignorées), au clavier ou à la souris, avec la région. La ville choisie est gardée avec ses coordonnées : plus de géocodage, plus de « ville introuvable ».

**Le capteur de la maison.** Un capteur Aqara marqué « extérieur » — ou rangé dans une pièce nommée Jardin, Balcon, Terrasse… — affiche sa vraie mesure en badge à côté de celle du modèle.

**BUDs suit le ciel réel**, une fois par changement de ciel, et le nœud Météo du Flux reçoit chaque relevé automatique.

### Maison

**Plus de Raccourcis.** Le dossier « BUD Maison » et `/usr/bin/shortcuts` quittent BUD. Le panneau parle directement aux ponts, réunis dans `SmartHomeHub` :
- **Somfy TaHoma** — API locale Developer Mode : découverte Bonjour `_kizboxdev._tcp` (code PIN lu dans l'enregistrement TXT), port 8443, jeton Bearer, certificat accepté seulement s'il descend de l'autorité Overkiz *et* porte le nom de la box, même jointe par son adresse IP. Volets : `setClosure`, `open`, `close`, `my`, `stop`. Pièces lues dans l'installation.
- **Aqara** — Open API v3, région explicite (Chine `open-cn.aqara.com`, Europe `open-ger.aqara.com`, et les autres), signature MD5 des en-têtes, code de vérification puis jetons, renouvellement automatique sur le code 108. Pièces, température, humidité, contacts, prises, batteries.
- **Caméra G3** — RTSP local : test de joignabilité, image par ffmpeg, flux dans VLC ou IINA. macOS ne lit pas le RTSP seul, et BUD ne livre pas de décodeur tiers : sans eux, il le dit.
- **Netatmo Énergie** — OAuth2 par `ASWebAuthenticationSession`, avec contrôle du `state` ; `homesdata`, `homestatus`, `setroomthermpoint` (demi-degrés), `setthermmode` (Planning, Absent, Hors-gel).

**Les secrets au trousseau**, sous un service à part (`fr.lahbib.bud.home`), lisibles seulement Mac déverrouillé et jamais synchronisés. Sur disque, `home-bridges.json` ne garde que les ponts et vos pièces.

**Une grille par pièce**, des filtres, des **scènes multi-ponts** composées de ce qui est installé (*Départ*, *Retour*, *Nuit*, *Hors-gel*), et des tuiles spécialisées : volet, chauffage, caméra, capteur, contact, prise. Chaque commande affiche la vraie réponse, puis l'état est relu ; chaque pont affiche sa vraie erreur. Les ponts sont relus toutes les deux minutes tant que le panneau est ouvert.

**Au chat** : « ferme les volets du salon », « volets à 40 », « chauffage à 20 », « mode absent », « départ », « allume la prise ».

**macOS 15** demandera l'autorisation *Réseau local* à la première recherche de la box TaHoma : elle est déclarée dans le paquet.

## 26.0 — des agents réels, et un quatrième

**Plus de démo, plus de simulation, plus de données d'exemple.** Le bouton *Démo* et le bouton *Visages* quittent le Flux, *Simuler* quitte l'inspecteur, et `BudFlowSamples.swift` quitte le dépôt ; le bouton *Simuler* de l'onglet Agents, qui fabriquait une fausse demande, devient *Relire*. Le contrat `BudAgent` n'a plus de méthode `simulate` : un agent tourne sur le vrai Mac ou ne tourne pas. Sans entrée, il dit qu'il attend ; en échec, il dit pourquoi ; et BUDs prend l'expression du résultat réel.

**Fichiers, PDF & OCR**, nouvel agent, entièrement local. Des PDF ou des images glissés sur le Flux — un liseré dit que le dépôt sera pris — ou sur le chat — BUD répond par une bulle avec les opérations possibles —, ou choisis par *Fichiers…* et par la pilule *Outils*.
- *Texte (OCR)* : `VNRecognizeTextRequest`, mode précis, français et anglais. Pour un PDF, le texte que la page porte déjà d'abord, la reconnaissance seulement pour les pages scannées. Le texte va au presse-papiers, dans un `.txt` à côté de l'original, et en extrait dans le chat.
- *Fusionner* : PDFKit, dans l'ordre reçu. Moins de deux PDF, un PDF protégé : refus, avec la raison.
- *Compresser* : PDF réécrits avec réduction des images (options PDFKit à partir de macOS 13.4, filtre « Réduire la taille du fichier » d'Aperçu sur Monterey), images réencodées par ImageIO à leur résolution, métadonnées et orientation comprises — JPEG, ou HEIC quand il y a de la transparence. Le gain est mesuré en octets ; un résultat plus gros que l'original est retiré et dit « déjà optimisé ».
- Jamais d'écrasement : « rapport (fusion).pdf », « photo (compressé).jpg », un numéro si le nom est pris, Téléchargements si le dossier est en lecture seule.

**Nettoyage & Rangement range vraiment.** Le Bureau rejoint les sources : les fichiers non ouverts depuis 30 jours sont proposés au rangement dans `Documents/Bureau rangé par BUD/<Images|PDF|Documents|Captures…>`, sans écrasement. La fiche mêle désormais corbeille et rangement, et chaque échec garde sa vraie raison — droits insuffisants, fichier disparu entre l'analyse et la validation.

**Cybersécurité** : ports inhabituels repérés ; liens raccourcis déroulés auprès du raccourcisseur, jusqu'à trois sauts, sans jamais contacter la destination — analysée à son tour ; **VirusTotal** en option, avec votre clé, en consultation seule (jamais de soumission), quatre adresses par analyse pour tenir dans le quota gratuit ; erreurs réelles distinguées — hors ligne, clé refusée, quota atteint. Les verdicts en ligne sont gardés 24 h. Sans lien : « En attente d'URL ou de lien à analyser ».

**Météo & Maison** : un relevé qui échoue — ville introuvable, service muet — est un échec avec sa raison, et l'ancien relevé n'est plus présenté comme frais.

**L'inspecteur ne connaît plus les agents par leur nom.** Chaque agent déclare ses boutons, son champ de saisie, ce qu'il a en main, et s'il prend des fichiers déposés : un cinquième agent n'aura rien à demander à la vue.

## 25.9 — la mise à jour, aussi depuis le chat

**« Mets à jour BUD »**, ou *Outils → Mises à jour* : BUD interroge les releases et répond dans le fil. Une version trouvée devient une bulle avec « Installer et redémarrer », qui passe par la même confirmation que la bannière. BUD à jour : il le dit, l'air content. Canal injoignable : il le dit aussi, l'air déçu. Une installation déjà en cours n'en déclenche pas une seconde.

**Une seule confirmation pour tous les chemins.** La carte « À propos » installait au clic, sans prévenir que BUD allait quitter ; elle passe désormais, comme la bannière et le chat, par la même question — qui annonce aussi le mot de passe quand le dossier est protégé, et refuse d'emblée l'image disque ou la translocation.

## 25.8 — un libellé qui tient

Le bouton de la bannière disait « Mettre à jour maintenant » dans 118 points : le texte débordait. Il dit « Mettre à jour » ; la confirmation qui suit dit le reste.

## 25.7 — le contrôle de démarrage, sans expression régulière

Le script de remplacement reconnaissait le nouveau BUD par `pgrep -f`, qui lit le chemin comme une expression régulière : installé dans un dossier dont le nom contient « + » ou des parenthèses, BUD aurait été jugé absent et la mise à jour annulée à tort. La comparaison est désormais exacte — la commande du processus doit *commencer* par le chemin de l'exécutable — et ne peut pas se trouver elle-même. Quatre scénarios ont été rejoués avec de vrais processus : paquet sain, paquet qui plante au lancement, paquet qui meurt après deux secondes, ancien BUD qui refuse de quitter.

## 25.6 — la mise à jour, de bout en bout

**Une bannière dans la barre latérale.** Quand une version paraît, une carte de verre se pose au-dessus de la pastille d'état, visible depuis n'importe quel onglet : la version, la première ligne des notes, « Mettre à jour maintenant », et les notes complètes lisibles dans BUD. La navigation remonte d'autant au lieu d'être recouverte. Rien à dire, pas de bannière.

**Une progression qui dit où l'on en est.** *Téléchargement… 42 %* avec « 8,1 Mo sur 19 Mo », puis *Vérification de l'empreinte*, *Extraction*, *Vérification du paquet*, *Installation et redémarrage*. La barre glisse vers sa valeur au lieu de sauter, un reflet la parcourt, et quand la durée est inconnue une navette remplace le pourcentage plutôt que d'en inventer un. Le téléchargement s'annule.

**BUDs suit** : cool quand une version est trouvée, au travail pendant toute l'installation, déçu si le réseau lâche.

**Un seul état pour toute l'application.** `BudUpdateManager` porte la vérification, le téléchargement — par une session à délégué, qui rapporte chaque bloc reçu — et l'installation. La carte « À propos » et la bannière l'observent : elles ne peuvent plus se contredire.

**Le paquet extrait est interrogé avant de toucher à quoi que ce soit.** Exactement un `BUD.app` à la racine de l'archive, le même identifiant que l'application installée — une archive qui contiendrait autre chose ne prendra pas la place de BUD —, la version annoncée, et l'architecture de ce Mac. L'empreinte SHA-256 publiée avec la release est vérifiée avant l'extraction. Jusque-là, tout se passe dans un dossier temporaire : un échec ne coûte qu'un téléchargement.

**Le script de remplacement attend BUD par son PID**, et non plus par son nom, qui désignait aussi un second BUD lancé à côté. Vingt secondes de politesse, puis il insiste. Il met l'ancien paquet de côté au lieu de l'effacer, pose le nouveau, le relance, et vérifie qu'il tient : présent en quinze secondes et encore là quatre secondes après. Sinon l'ancien revient et c'est lui qui redémarre. Au lancement suivant, BUD dit ce qui s'est passé.

**Dans un dossier protégé, macOS demande le mot de passe, et BUD attend la réponse.** Si l'on refuse, BUD ne quitte pas. Le script tourne alors en administrateur, rend le paquet à son propriétaire d'origine, et relance BUD en votre nom — un BUD lancé par root aurait d'autres réglages et un autre trousseau.

**Les cas qui ne peuvent pas marcher sont dits avant.** Lancé depuis l'image disque, ou isolé par Gatekeeper (translocation), BUD ne peut pas se remplacer : il le dit et explique quoi faire, au lieu d'échouer à mi-chemin.

**Un journal** : `update.log` garde la trace de chaque remplacement.

## 25.5 — les outils dans le chat

**L'onglet Outils disparaît ; ses outils passent dans le chat.** Une pilule « Outils », en verre sombre, ouvre la rangée de suggestions juste au-dessus du champ. Un clic ouvre le menu vers le haut, par-dessus la conversation : il sort du coin de la pilule avec un léger ressort, et y rentre plus vite qu'il n'en est sorti. Un clic ailleurs ou Échap le referme. Le chevron se retourne pour pointer vers le menu.

**Quatre familles** : Capture (écran, fenêtre, zone, zone vers le presse-papiers), Système (veille du Mac, veille de l'écran, verrouillage, clair/sombre, corbeille, réseau, batterie), Agents (rangement, cybersécurité, météo et maison, ceux du Flux), Plus (raccourcis clavier, Finder, Terminal). Une main ou un sablier, à droite d'un outil, annonce qu'il demandera votre accord.

**Une seule bulle par outil.** Elle tourne pendant le travail, puis devient le résultat : une coche ou un point d'exclamation, le texte, et selon l'outil une miniature — la capture, réduite par ImageIO plutôt que chargée en entier — et un geste au clic : « Afficher dans le Finder », « Ouvrir les réglages », « Examiner dans le Flux ».

**BUDs suit.** Réfléchi pendant une question, au travail pendant l'exécution — les billes du tréma jonglent —, puis content, attentif ou déçu selon le résultat. Les agents du Flux gardent la main sur leur propre expression.

**Les gestes qui interrompent attendent.** La mise en veille du Mac part après un compte à rebours de cinq secondes, le verrouillage après trois : un anneau se vide dans une barre qui remplace les suggestions, avec « Annuler » et « Maintenant ». Vider la corbeille, irréversible, attend un clic. Le message part avant la veille, pour qu'on le lise au réveil.

**La capture demande la permission avant, plutôt que de rater après.** Sans « Enregistrement de l'écran », macOS rend une image vide : BUD vérifie l'autorisation, déclenche la demande du système la première fois, et sinon propose d'ouvrir le bon réglage. Le panneau se replie pendant la prise, puis revient sur le chat avec la miniature.

**Dit ou tapé, c'est le même chemin.** « Mets le Mac en veille », « capture la fenêtre », « verrouille », « vide la corbeille », « analyse ce lien » passent par les mêmes outils que la pilule : même confirmation, même bulle. La corbeille, vidée jusqu'ici sans question depuis le chat, demande maintenant confirmation.

**Pour la suite** : un outil est un `BudTool` inscrit dans `BudToolCatalog`. La pilule, le menu, la reconnaissance des phrases et les expressions suivent.

## 25.4 — le Flux

**Une vue des agents à la manière de n8n.** Nouvel onglet Flux, sous Agents : trois colonnes de nœuds sur une trame de points — les sources que les agents lisent, les agents, et BUDs en sortie. Les liens sont des courbes qui partent et arrivent à l'horizontale ; quand un agent travaille, les siens s'animent dans sa couleur, avec des tirets qui avancent et une perle qui circule. Chaque nœud porte un badge d'état : Prêt, En cours, OK, Alerte, Échec, À valider. Un clic sélectionne, un double clic exécute.

**BUDs est le nœud de sortie, en vrai.** Un BUDs miniature y vit, avec un halo de la couleur de son expression, et il change de visage en même temps que celui du bureau et de l'encoche. Pendant qu'un agent travaille, il prend l'état « au travail » : visage concentré, et les deux billes du tréma qui jonglent — quand l'une est en haut, l'autre est en bas. Puis l'expression du résultat : content, réfléchi, agacé, étourdi, cool ou déçu.

**L'inspecteur** montre le nœud choisi : ce qu'il fait, son état, quand il a tourné, ses boutons Simuler et Exécuter, et les cartes de son dernier résultat, compactes à la manière des widgets iOS. La carte météo y a son vrai ciel animé, en petit ; les cartes de la maison se touchent et s'allument comme des accessoires.

**Rien ne se supprime sans fiche.** Ce qui toucherait au disque revient sous forme de fiche d'approbation : une case par élément, sa raison, sa taille, le total qui suit les coches, et un bouton qui dit ce qu'il va faire. Seuls les installeurs anciens arrivent cochés ; les applications et leurs restes attendent votre coche. Tout part à la corbeille, jamais à la destruction.

**Trois agents pour commencer.**
- *Nettoyage & Rangement* : installeurs déjà utilisés, gros fichiers oubliés et fichiers suspects des téléchargements, applications non ouvertes depuis 120 jours avec leurs restes dans la bibliothèque. Les apps d'Apple, celles qui sont ouvertes et BUD lui-même ne sont jamais proposées.
- *Cybersécurité* : les liens du presse-papiers, d'un champ où coller une adresse, et des derniers messages. Adresses IP nues, punycode, lettres cyrilliques mêlées, raccourcisseurs, extensions à risque, « @ » trompeurs, sosies de marques — paypa1, micros0ft. Le courrier passe par l'analyse déjà en place. En option, Google Safe Browsing avec votre propre clé, rangée dans le trousseau : seules les adresses des liens partent.
- *Météo & Maison* : le ciel du moment, et les commandes de chauffage, de lumières et de caméra trouvées dans votre dossier de raccourcis Maison.

**Un registre pour la suite.** Un agent est une classe conforme à `BudAgent`, inscrite d'une ligne dans le catalogue. Le graphe, les liens, les états, la fiche et les cartes suivent seuls.

**Une démo sans rien toucher.** « Démo » lance les trois agents sur des données d'exemple — la fiche fonctionne, la corbeille non. « Visages » passe les huit expressions en revue.

## 25.3 — Météo et Maison

**Une section Maison, avec la météo et vos objets connectés.** Elle prend place dans la barre latérale, entre Communication et Travail.

**La météo, comme dans l'application d'Apple.** Le fond n'est pas une image : c'est un ciel qui bouge. Soleil qui respire, rayons qui tournent à peine, nuages sur trois plans qui dérivent chacun à sa vitesse — c'est la différence de vitesse qui donne la profondeur —, pluie oblique plus ou moins dense selon l'intensité, neige qui tombe en se balançant, brouillard en bandes, et l'orage qui illumine tout le ciel à intervalles irréguliers. La nuit, la lune et des étoiles qui scintillent. Huit ciels, chacun de jour et de nuit.

**La disposition est celle de Météo** : la ville, la température en grand et en fin, le ciel en mots, maximum et minimum. Puis douze heures en bande, avec le ressenti, le vent et l'humidité. Puis sept jours, chacun avec une barre qui situe ses températures dans celles de toute la semaine, colorée du bleu froid à l'orange chaud ; un point blanc marque la température actuelle sur celle d'aujourd'hui. La probabilité de pluie s'affiche sous le symbole quand elle dépasse 20 % — à 10 %, elle inquiéterait pour rien.

**La source : Open-Meteo, pas WeatherKit.** WeatherKit exige un compte développeur payant ; Open-Meteo est gratuit et sans clé pour un usage personnel, sous licence CC BY 4.0 — d'où la mention de la source en bas du panneau, qui est une condition et pas une politesse. Seules partent de la machine les coordonnées de la ville choisie, arrondies au centième. BUD ne demande pas la position du Mac. Le relevé a lieu toutes les trente minutes au plus et le dernier est gardé : la météo s'affiche dès l'ouverture.

**La scène ne s'anime que si on la voit.** Panneau caché, fenêtre repliée ou masquée : l'horloge s'arrête ou ne dessine plus. Les gouttes et les étoiles sont tirées une fois, d'une graine fixe, et recommencent leur course au lieu d'être recréées.

**Une pastille Météo pour l'aperçu**, dont l'icône suit le ciel du moment. Et dans le chat ou à la voix : « quel temps fait-il ? », « va-t-il pleuvoir ? ».

**La Maison, par Raccourcis.** HomeKit n'est pas ouvert aux applications AppKit : Apple le réserve sur Mac aux applications Catalyst munies d'un droit délivré à un compte payant. Raccourcis, lui, sait « Contrôler la maison », et macOS permet de lancer un raccourci depuis n'importe quel programme. Créez dans Raccourcis un dossier « BUD Maison », un raccourci par commande — « Lumière salon », « Bonne nuit » —, et BUD les présente en tuiles, comme l'application Maison. Le panneau explique la marche à suivre tant que le dossier est vide.

**BUD ne voit jamais vos appareils.** Il ne reçoit aucun accès à HomeKit et ne peut lancer que ce que vous avez mis dans ce dossier. Le nom du dossier se change dans le panneau.

**Les tuiles s'allument comme des accessoires** : une pastille de couleur et un symbole devinés d'après le nom — ampoule, lune, prise, thermomètre, serrure, volets… —, un anneau qui tourne pendant l'exécution, puis une coche ou un point d'exclamation avec le message rendu par le raccourci. Un raccourci qui se termine par « Afficher le résultat » peut ainsi répondre « Salon allumé ». Au-delà de vingt secondes, il est arrêté.

**À la voix aussi** : « Hey Bud, lumière salon ». BUD compare des mots, pas des phrases : « allume le salon » trouve « Lumière salon », mais un mot vague partagé par trois commandes ne déclenche rien. BUDs est fier quand ça marche, perplexe sinon.

**Correction : l'écoute « Hey Bud » est enfin retenue.** Le réglage était enregistré mais jamais relu depuis 24.5 ; il revenait éteint à chaque lancement.

## 25.2 — le lecteur réduit

**La pastille Musique se déplie en lecteur, sur place.** Un clic dessus ne quitte plus l'aperçu pour le grand panneau : elle s'étire en un petit lecteur — pochette, titre, artiste, avancement, précédent, lecture, suivant. On change de morceau sans perdre ce qu'on faisait.

**Il naît de la pastille, littéralement.** Son rectangle part de celui de la pastille cliquée et s'étire jusqu'à la largeur de l'aperçu, avec un léger dépassement, en gardant sa couleur. Un lecteur qui apparaîtrait ailleurs, en fondu, ne dirait pas d'où il vient. Les pastilles s'effacent pendant qu'il grandit, et son contenu n'apparaît qu'une fois la coque presque dépliée : un titre qui s'étire avec elle serait illisible le temps du mouvement. Il se replie plus vite qu'il ne s'ouvre — en refermant, l'attention est déjà ailleurs.

**Il montre le morceau en pause aussi**, pochette comprise : c'est justement là qu'on veut le relancer. Sans morceau, il dit « Rien en lecture », et le bouton lecture lance Musique — il fait ce qu'il promet. Pendant la lecture, un petit égaliseur se pose sur un coin de la pochette.

**La barre d'avancement glisse.** Elle avance entre deux relevés au lieu de sauter de quatre secondes en quatre secondes.

**Chaque commande repousse la fermeture de l'aperçu** : il ne se replie pas entre deux « suivant ». Lecture et pause changent d'icône au clic, sans attendre Musique. Un clic dans le lecteur mais à côté d'un bouton ne fait rien — ouvrir le grand panneau parce qu'on a visé à côté de « suivant » serait une punition. La pochette et le titre, eux, y mènent ; le chevron replie le lecteur dans sa pastille.

## 25.1 — BUDs

**Le compagnon s'appelle BUDs, et il a sept visages rendus.** Neutre, content, réfléchi, déçu, en colère, étourdi, cool. On ne repeint plus les traits en code : chaque expression est votre rendu, visage compris, et BUD choisit le bon puis l'anime.

**Les sept rendus ont exactement le même cadrage**, au pixel près. C'est ce qui rend les transitions possibles : le nouveau visage est posé sur l'ancien en fondu, la silhouette ne bouge pas, seul le visage change. Fondre les deux à demi aurait creusé la silhouette au milieu du passage ; poser l'un sur l'autre la garde pleine.

**Chaque changement d'expression est un geste.** Le corps s'étire un instant, se tasse, puis reprend sa posture — c'est ce qui fait passer une expression pour un mouvement plutôt que pour un changement d'image. Le fondu dure seize centièmes : à deux dixièmes, on apercevait les deux visages superposés.

**Les billes sont deux calques, plus un.** Elles rebondissent chacune avec son déphasage. Ensemble elles avaient l'air d'un seul objet ; décalées, d'antennes. Elles sont prises sur le rendu neutre et partagées par les sept : d'un rendu à l'autre elles ne diffèrent que de reflets, sur moins de 1,4 % de leur surface, et un jeu unique évite qu'elles « sautent » à chaque changement.

**Treize humeurs, sept visages.** Le visage dit l'émotion, la posture dit le reste : « écoute » et « alerte » partagent le visage neutre, mais l'une se dresse et l'autre tremble. Au repos BUDs sourit — le neutre, avec sa bouche plate, est un visage d'attention, et le montrer en permanence donnerait un compagnon qui boude.

**La musique met les lunettes.** Pendant la lecture, BUDs danse avec le rendu cool. C'est le seul cas où le décor décide du visage : une humeur passagère — une colère, un échec — reste prioritaire tant qu'elle dure.

**Dans le notch, les sept se lisent.** Ces rendus ont un plateau de visage bien plus grand que l'illustration précédente : à 34 × 32 points, les yeux et la bouche restent nets, sans l'agrandissement optique qu'il fallait avant.

**En thème clair, une ombre douce détache le compagnon.** Les rendus sont blancs ; sans elle, le corps se confondait avec le panneau et on ne voyait plus que le visage. En thème sombre elle salirait le contour, elle n'y est pas.

**L'habillage s'appelle BUDs** dans Réglages. Le choisir enchaîne les sept visages, et recliquer rejoue la démonstration.

## 25.0 — BUD partout, et neuf humeurs

**Le notch ne connaissait pas le logo.** Le panneau savait traiter l'habillage Logo, le notch appelait `draw` directement et montrait donc toujours le personnage vectoriel, quel que soit votre réglage. Un aiguillage dupliqué est un aiguillage qu'on oublie quelque part : il n'y en a plus qu'un, `render`, par lequel passent les trois vues.

**Et votre choix ne survivait pas au redémarrage.** L'état relu bornait l'habillage à 2, une limite héritée d'avant le logo : elle ramenait le 3 à 0 à chaque relecture. Le genre de défaut qui ne se voit qu'au deuxième lancement, et qui explique peut-être pourquoi vous retrouviez le dessin vectoriel.

**Le logo devient l'habillage par défaut.** Une installation qui n'avait jamais touché au réglage le reçoit ; celle qui avait choisi un dessin vectoriel le garde. On ne remplace pas un choix, on comble un vide — et un témoin distingue désormais « il a choisi À plat » de « il n'a jamais choisi ».

**Cinq humeurs de plus, neuf en tout.** Chacune reste attachée à un fait.

- **Écoute** — la veille a entendu « Hey Bud ». Yeux ouverts et immobiles : un regard qui balaie dit qu'on cherche, pas qu'on écoute. La vie est dans la pulsation, et les billes montent au même rythme, comme deux antennes.
- **Parle** — BUD répond. La bouche s'ouvre sur deux fréquences superposées, parce qu'une bouche qui bat à intervalle régulier mâche au lieu de parler.
- **Fier** — une tâche a abouti. Le même visage que la joie, poussé : des arches plus hautes, une bouche plus large. Si c'était un autre dessin, on ne lirait plus BUD. Le corps se redresse — la fierté se tient droite, elle ne saute pas.
- **Déçu** — une opération a échoué. Les arches retournées, et c'est le seul changement nécessaire : l'œil lit une joie renversée avant toute autre chose. Le corps se tasse, parce qu'un visage triste sur un corps qui respire normalement se lirait comme une grimace passagère.
- **Perplexe** — BUD n'a pas compris. Un œil grand ouvert, l'autre plissé, les sourcils en désaccord. L'asymétrie est tout le message : deux yeux traités pareil ne disent jamais le doute.

**Le visage grandit quand le compagnon rétrécit.** Dans le notch replié, BUD tient dans 34 × 32 points et la cavité du U n'y fait que douze points sur sept — toutes les humeurs s'y ressemblaient. C'est le principe de l'icône : on la redessine, on ne la rétrécit pas. Le visage est agrandi d'un peu plus d'un cinquième en dessous de soixante points. Pas davantage : à une fois et demie, les arches débordaient de l'anneau.

**L'aveu d'incompréhension n'est plus écrit deux fois.** Pour savoir s'il faut prendre l'air perplexe, le panneau compare le début de la réponse à une phrase nommée, définie au seul endroit qui la produit. Une phrase dupliquée aurait fini par diverger, et le visage aurait souri en disant « je n'ai pas saisi ».

**La démonstration montre les neuf**, à onze dixièmes de seconde chacune, et se rejoue en recliquant sur l'habillage.

## 24.9 — deux encres, et un fond

**Votre logo existe maintenant en noir et en blanc, et BUD choisit.** L'illustration claire sur les thèmes sombres, la noire sur les clairs. Jusqu'ici il n'avait que la blanche : sur un fond clair on voyait les deux billes et plus rien du corps. Le suffixe des fichiers dit la couleur de l'encre, pas celle du fond.

**Le visage se repeint dans l'encre du corps.** Un compagnon noir avec des yeux blancs ne serait pas le même dessin. Le léger poids vers le bas des traits est conservé dans les deux cas, mais inversé : sur l'encre noire c'est un éclaircissement, parce qu'un dégradé qui va vers le noir sur du noir ne se voit pas.

**Le splash a un fond.** Sa fenêtre est transparente : sans carte, le mot flottait sur le papier peint, lisible ou non selon ce qu'il y avait dessous. Une carte règle la question et le choix de l'encre avec — illustration claire sur carte sombre, noire sur carte claire, contraste garanti quel que soit l'écran.

**Le mot retrouve son visage dessiné.** En 24.8 il fallait le repeindre : les traits de l'image au damier étaient des lignes fines qui n'auraient pas survécu au détourage. Les nouveaux fonds unis les rendent extractibles, et l'original est plus fin que tout ce qu'on repeindrait. Le compagnon, lui, garde son visage peint en code — sans quoi il sourirait même en colère.

**Le détourage est devenu exact.** Fonds unis, plus de damier à soustraire. Un piège demeurait, et il n'était pas symétrique : sur la version noire, les reflets spéculaires sont presque blancs, donc presque de la couleur du fond, et un alpha tiré de la seule luminance les aurait percés — la lettre trouée là où elle brille le plus. D'où deux canaux combinés, la couverture pour le bord lissé et une silhouette érodée pour forcer l'opacité à l'intérieur.

**Le B et le U se touchent dans la version noire.** Les deux rendus du mot se recouvrent à 98,5 % : ce sont les mêmes formes. La géométrie est donc relevée une seule fois, sur la version blanche où les lettres sont séparées, et les deux sont découpées aux mêmes rectangles — les calques se superposent exactement et le code n'a qu'une table de positions à connaître.

**Les deux rendus du Ü diffèrent de trois pour mille** sur la position du visage. BUD prend la moyenne : trancher pour l'un aurait décalé l'autre.

## 24.8 — un démarrage qui s'annonce

**Le mot est découpé en cinq calques** — B, U, D et les deux billes — et chacun entre à son tour. C'est le décalage qui fait l'effet : un mot qui apparaît d'un bloc n'a pas de mouvement, il a une transition.

**L'entrée est élastique, pas freinée.** Chaque pièce dépasse sa place de quelques points puis y revient. Une courbe qui s'arrête pile à l'arrivée a l'air retenue ; un léger dépassement a l'air d'avoir du poids. C'est une sinusoïde amortie, dont l'amortissement se règle d'un seul nombre, et non une approximation en trois segments. Les lettres montent, les billes tombent — ce sont des billes.

**Un reflet traverse le mot une fois posé.** Il est composé en « sourceAtop » : il ne marque que ce qui est déjà dessiné, donc les lettres, et jamais le fond entre elles. Il s'atténue à ses deux bouts, sans quoi on verrait passer un rectangle, et il est incliné — un reflet vertical a l'air d'un essuie-glace.

**Le visage du U est peint par le même pinceau que le compagnon.** Ses traits d'origine sont des lignes fines qui ne tiennent à rien et n'auraient pas survécu au détourage. Les repeindre règle du même coup l'écart que je vous signalais : le démarrage et le notch montrent maintenant exactement la même tête.

**Le carillon est calculé, pas téléchargé.** Un arpège de do majeur sur quatre notes, chacune avec ses partiels et sa décroissance — une cloche n'est pas une sinusoïde. L'attaque est adoucie sur huit millisecondes : sans elle, le saut à pleine amplitude produit un clic que l'oreille entend avant la note. Mono 32 kHz, 1,55 s, crête à −3 dB : on ne sursaute pas au lancement. Il se tait quand vos sons sont coupés.

**La version et « by Lahbib.AI »** montent de six points en apparaissant, le même geste que les lettres en plus discret, pour que le bas de l'écran appartienne au même mouvement.

**Ce que le détourage a demandé.** L'image reçue est un aplat : le damier de transparence y est peint, et il n'est pas régulier — redimensionné sans respecter les proportions, ses carreaux font 40 px de large pour 49 de haut. Le modéliser pour le soustraire a échoué deux fois. Ce qui a marché tient à une observation plus simple : un carreau clair fait deux mille pixels, l'intérieur d'une lettre en fait trois cent mille, et la taille des amas suffit à les séparer. Les deux billes, plus grises que les carreaux clairs, ont été prises par leur contour sombre.

**Les contre-formes restent creuses.** Boucher tous les trous bouchait aussi les deux creux du B et celui du D, et le damier d'origine réapparaissait à l'intérieur des lettres. Seules les piqûres d'anticrénelage sont bouchées ; un creux de plus de deux mille cinq cents pixels est une contre-forme et reste transparent.

## 24.7 — le compagnon a des humeurs

**Nouvelle illustration, et un découpage qui change tout.** Dans la précédente, le visage était fondu dans le dégradé du corps : impossible de le modifier sans repeindre votre dessin. Dans celle-ci, les yeux et la bouche sont des îlots clairs qui flottent dans l'ouverture du U, sans toucher l'anneau. Ils ont donc pu être retirés proprement et repeints en code — c'est la différence entre un compagnon qui bouge et un compagnon qui a des humeurs.

**Les traits ne sont pas replacés au jugé.** Leur position est relevée sur votre illustration, en fractions de la boîte du visage : œil gauche à 23 % de sa largeur, œil droit à 76 %, bouche à 51 %. Toutes les humeurs se posent exactement là où le visage était dessiné.

**Quatre humeurs, et chacune a son corps autant que son visage.** Une expression posée sur une posture qui la contredit ne se lit pas — on croit au dessin le moins ambigu des deux.

- **Normal** — le visage d'origine : deux arches et la bouche ouverte. Respiration lente.
- **Colère** — la colère est dans les sourcils, pas dans les yeux : deux barres qui plongent vers le nez, bouche renversée. Le corps se tasse et tremble ; la colère n'allonge pas, elle ramasse.
- **Étourdi** — spirales et bouche ondulée. La tête tangue sur deux sinus de périodes différentes, qui ne repassent jamais par le même point.
- **Réfléchi** — les deux pupilles partent du même côté, en haut : séparées, on lirait un strabisme et non une réflexion. Un sourcil levé fait basculer la lecture de « distrait » à « il réfléchit ». Tête penchée d'un seul côté, immobile.

**En dessous d'une certaine taille, on enlève du détail plutôt que de le rétrécir.** Le compagnon vit dans un notch de vingt-huit points : une spirale y deviendrait une tache grise, alors que deux croix s'y lisent encore. Les quatre humeurs ont été vérifiées à la taille réelle du notch avant d'être retenues.

**Une humeur qui ne dit rien de vrai est un gadget.** Chacune est attachée à un fait. BUD réfléchit quand il prépare vraiment une réponse dictée. Il se fâche quand un message dangereux **nouveau** arrive — comparé aux identifiants connus et non au nombre, sinon supprimer un message dangereux et en recevoir un autre passerait inaperçu. Il s'étourdit quand il ne trouve pas ce qu'on lui a demandé. La colère ne sert qu'à ça : si elle servait aussi pour un relevé qui échoue ou un disque plein, elle ne voudrait plus rien dire.

**Les humeurs sont passagères par construction.** Une échéance les éteint ; il n'y a rien à remettre en place. Un état qu'il faut penser à annuler finit toujours par rester allumé.

**Choisir l'habillage Logo joue les quatre à la suite.** Une démonstration qu'on ne demande pas deux fois vaut mieux qu'un écran de réglages de plus.

## 24.6 — votre logo prend vie

**Trois images dans le paquet**, tirées de votre illustration : le mot entier, et le Ü coupé en deux calques — les deux billes d'un côté, le U avec son visage de l'autre, sur la même toile et aux mêmes dimensions, de sorte qu'ils se superposent sans calcul.

**C'est ce découpage qui rend l'animation possible sans retoucher le dessin.** Les billes montent et penchent pendant que le corps se tasse, les pieds au sol. Au repos, la respiration vaut un sixième du rebond de la danse : assez pour qu'on voie que BUD est vivant, pas assez pour qu'il s'agite. Pendant la lecture, le rebond est franc et la tête penche en mesure. En alerte, il tremble sans monter — une alerte qui saute de joie dit le contraire de ce qu'elle doit dire.

**Ce que BUD n'anime pas, et pourquoi.** Le visage est peint dans le corps de votre illustration. Le faire cligner demanderait de l'effacer puis de reconstituer ce qu'il y a dessous, c'est-à-dire de repeindre votre dessin. BUD anime donc ce qui se déplace et laisse l'expression telle que vous l'avez dessinée.

**L'habillage « Logo »** s'ajoute aux trois autres dans Réglages → Habillage. Les anciens restent : le dessin vectoriel sert de secours si le paquet ne porte pas les images, et il n'y a jamais de case vide.

**L'écran de démarrage dure une seconde et demie et ne retient rien.** Il couvre le temps de construction des vues — sans rien à l'écran, on clique deux fois sur l'icône. BUD finit de se construire derrière lui et le splash s'efface seul ; il ne prend ni le clic ni le clavier. Un écran de démarrage qui fait attendre est pire que pas d'écran du tout. Sa progression est portée par une horloge et non par des animations enchaînées, pour qu'il sache où il en est si une trame saute.

**Les images traversent l'installateur en base64.** `base64 -D` et non `-d` : Monterey embarque la version BSD, qui ne connaît que `-D`, et les macOS récents acceptent les deux. Les trois fichiers ont été décodés et comparés à l'octet près.

## 24.5 — répondre à la voix

**« Hey Bud, réponds au mail de Free. »** Le mot d'activation déverrouille, la phrase qui suit est la commande.

**L'écoute permanente est un interrupteur, pas un défaut.** Elle s'arme dans Réglages et l'interface le montre tant qu'elle l'est. Le micro reste ouvert, la reconnaissance tourne sur le processeur, et sur batterie cela se sent : personne ne doit le découvrir après coup. Ce qui est entendu ne quitte pas la machine — même moteur sur l'appareil que la dictée, même refus de repli sur les serveurs d'Apple.

**Un moteur audio, deux modes, jamais les deux à la fois.** On ne peut pas poser deux prises sur la même entrée : armer le mot d'activation pendant une dictée ferait tomber l'application. La dictée prend la place, et la veille se réarme seule après. La tâche de reconnaissance ne vit qu'une minute environ : elle est renouvelée pendant un silence, jamais au milieu d'une phrase.

**« Hey Bud » se reconnaît de travers.** Le français n'écrit pas « Hey », et « Bud » n'est pas un mot du dictionnaire : la transcription rend « hey bude », « hé bud », « et bud ». Onze formes sont acceptées, et au-delà une distance d'édition d'un caractère. Neuf transcriptions sur neuf sont reconnues à l'essai.

**Le destinataire se retrouve par trois rangs de certitude** : le nom affiché, puis le domaine de l'adresse, puis l'objet. Sans nom trouvé, BUD le dit — il ne répond pas au premier message venu.

**L'apprentissage lit vos messages envoyés, et ne génère pas de langue.** `Sources/BudReplyStyle.swift` relève vos phrases réelles dans le dossier des envois, les classe par fonction — attaquer, demander, remercier, conclure — et les ressort par fréquence. Une proposition est donc un assemblage de **vos** phrases. Si vous écrivez toujours « Je fais suite à votre message. », la réponse commence par cette phrase-là, avec l'objet greffé dedans. Les citations du correspondant, la salutation et la signature sont retirées avant l'analyse : sans cela le répertoire apprendrait les phrases des autres, et « Bonjour, » se recollait à la phrase suivante au point qu'aucune habitude n'atteignait son seuil.

**L'ouverture et la clôture sont imposées** : « Bonjour, Monsieur ou Madame, » et « Cordialement, merci. ». Le style appris ne touche que le corps.

**Trois propositions, et rien ne part tout seul.** Accusé de réception, réponse sur le fond, demande de délai. Le tiroir s'ouvre **sous** le message, qui reste lisible au-dessus — répondre sans pouvoir relire ce à quoi on répond est une mauvaise façon de répondre. Il faut **Valider** avant que **Envoyer** s'active : une phrase dite à voix haute et mal entendue ne doit jamais atteindre un destinataire. Le marqueur « (votre réponse ici) » bloque la validation tant qu'il est là.

**Les mêmes gardes qu'au clic.** Un message dangereux demande confirmation, le `Reply-To` détourné est ignoré. La voix n'ouvre aucune porte que la souris n'ouvre pas.

## 24.4 — un mot de deux lettres

**`st` est un mot réservé d'AppleScript.** C'est un suffixe ordinal, de la famille de `st`/`nd`/`rd`/`th`, comme dans `1st item`. Les deux scripts de BUD commençaient par `set st to "stopped"` : aucun des deux ne compilait.

Deux conséquences, qui semblaient sans rapport. L'onglet Musique affichait « Rien en lecture » pendant que le son jouait, avec une erreur de syntaxe sous les boutons. Et la pochette ne s'était jamais affichée depuis le jour où je l'avais écrite — c'était le même mot.

**Les blocs `try` ne protégeaient rien.** Ils attrapent les erreurs d'exécution ; une erreur de compilation arrive avant que la première ligne ne s'exécute. Vingt lignes prudemment protégées ne valent rien si le script ne compile pas. Toutes les variables portent désormais un préfixe `bud`, qui ne peut collisionner ni avec un mot du langage ni avec un terme du dictionnaire de Musique — ni aujourd'hui ni dans la version d'après. Un contrôle automatique le vérifie.

**Musique annonce ses changements : BUD l'écoute.** `Sources/BudMusicFeed.swift` observe la notification distribuée `com.apple.Music.playerInfo`. Elle porte le titre, l'artiste, l'album, l'état et la durée, et elle a trois propriétés qu'AppleScript n'a pas : aucune autorisation à accorder, aucun processus à lancer, et une arrivée au moment du changement plutôt qu'au sondage suivant. Elle ne dit rien tant que rien ne change — c'est pourquoi AppleScript reste là, non plus comme source unique mais comme second témoin.

**La position n'est pas inventée.** La notification ne la porte pas. Elle n'est estimée que depuis un début de morceau, où elle vaut zéro ; une reprise après pause ne l'est pas, et là BUD préfère n'afficher aucune minuterie qu'une minuterie fausse. Entre deux relectures, une horloge locale fait avancer la barre une demi-seconde à la fois, au lieu de la faire sauter de quatre secondes.

**Ce que BUD ne sait pas, il ne l'affiche plus comme valant zéro.** Un volume de Musique illisible désactive le curseur au lieu d'afficher 50 ; des modes illisibles désactivent les deux boutons. Un curseur qui montre un chiffre inventé fait chercher longtemps pourquoi le son ne suit pas.

**Les erreurs techniques quittent l'interface.** Une autorisation manquante dit où cliquer ; Musique fermée se dit en trois mots. Une erreur de syntaxe, elle, est une faute de BUD : elle part dans `music.log` et l'interface se contente de dire ce qu'elle sait faire malgré tout.

**Les boutons répondent au clic, non à Musique.** Chaque commande applique d'abord l'effet attendu — l'icône se retourne, l'égaliseur s'éteint, la barre saute de quinze secondes — puis demande. La confirmation arrive quatre dixièmes plus tard et corrige si Musique a refusé. Plus rien ne traverse le fil principal : tout AppleScript passe par une file série, qui empêche aussi deux scripts de se voler leurs messages d'erreur. Le curseur de volume de Musique ne garde qu'une écriture en attente, la dernière, au lieu d'un processus par cran.

## 24.3 — le lecteur quitte les onglets pour un panneau

Un `NSPanel` rétractable remplace l'onglet Lecture, les pièces jointes s'ouvrent, et `setMode` ne masque plus les vues une à une — un mode qui en cache une par une est un mode qui en oubliera une.

## 24.2 — un système de sous-agents

**[`AGENTS.md`](AGENTS.md)** décrit le contrat ; `Sources/BudScripts.swift` l'exécute.

Un sous-agent est un exécutable qui reçoit du JSON sur son entrée standard et en rend sur sa sortie standard. Rien d'autre.

**Pourquoi des processus et non des greffons chargés dans BUD.** Un greffon partage la mémoire de l'application : un script qui boucle, épuise la mémoire ou plante emporte BUD avec lui — un processus, on le tue. Un greffon impose un langage et une interface binaire ; un processus accepte shell, Python, Swift compilé. Et surtout, un sous-agent se teste seul, sans lancer BUD : `echo '{}' | ./run`. C'est ce qui rend le système réellement extensible, bien plus que son API.

**Quatre règles de sûreté, dont aucune n'est décorative :**

- **Les entrées passent par l'entrée standard, jamais par la ligne de commande.** Un argument se retrouve dans la table des processus, visible de tout le système, et finit tôt ou tard interpolé dans un shell. BUD ne passe aucun argument.
- **Le dossier d'un agent ne doit être inscriptible que par son propriétaire.** BUD refuse d'exécuter un dossier ouvert en écriture au groupe ou à tous, et dit pourquoi : un tel dossier est une élévation de privilège, puisque quiconque peut y écrire fait exécuter son code sous votre compte, par BUD.
- **Délai maximal, puis mise à mort.** SIGTERM s'ignore, SIGKILL non : il suit deux secondes plus tard.
- **Sortie plafonnée à 256 Ko**, et environnement réduit à quatre variables.

Tout s'exécute hors du fil principal ; le résultat revient sur le fil principal.

**Trois sous-agents d'exemple**, posés au premier lancement et jamais réécrits ensuite — vos modifications survivent aux mises à jour.

- **`mail-actions`** relit le cache que BUD écrit déjà et en extrait paiements, échéances, confirmations et réponses attendues. Aucun accès au réseau, aucun identifiant : le travail coûteux est fait une fois par BUD, les sous-agents le relisent. **Un message signalé ne devient jamais une tâche** : « Confirmez votre compte sous 24 h » dans un courriel dangereux n'est pas une action à faire, c'est le piège — il remonte en avertissement.
- **`tidy-downloads`** classe les téléchargements par type, et **par défaut ne déplace rien** : il dit ce qu'il ferait. Un agent qui range des fichiers dès son installation est un agent qu'on désinstalle. Jamais d'écrasement, et les téléchargements en cours sont laissés tranquilles.
- **`watch-local`** regarde le disque, la corbeille, les caches et la dernière sauvegarde Time Machine. Chaque contrôle est indépendant et protégé, et le calcul de taille d'un dossier est borné en temps — parcourir une corbeille de cent mille fichiers ne doit pas occuper l'agent.

Les trois ont été exécutés contre un cache réaliste avant d'être embarqués : le courriel de hameçonnage est bien classé en avertissement et non en tâche, l'extension en majuscules est reconnue, le fichier en cours de téléchargement est ignoré, et l'homonyme est numéroté au lieu d'être écrasé.

**Depuis le chat** : « mes actions », « range mes téléchargements », « applique le rangement », « veille », « mes sous-agents ».

## 24.1 — Musique qui parle, volume sans latence

**Pourquoi la pochette et les métadonnées ne s'affichaient pas**

La cause n'était pas dans le code qui lit Musique, mais dans celui qui le fait tourner. `runShell` **jetait la sortie d'erreur**. Or un refus d'autorisation — « Not authorized to send Apple events to Music. (-1743) » — s'écrit entièrement sur stderr : BUD ne recevait qu'une chaîne vide, impossible à distinguer d'un lecteur à l'arrêt. Il affichait donc « Lancez un morceau dans Musique » alors que le vrai message était « je n'ai pas le droit de lui parler ».

Et cette autorisation se perd : macOS identifie une application autorisée par sa **signature**, BUD est signé à la volée, et chaque mise à jour en produit une nouvelle. L'accord donné à la version précédente ne vaut plus pour celle-ci — après huit mises à jour dans la journée, il y a toutes les chances qu'il ait sauté.

- `runShellDetailed` rend la sortie d'erreur et le code de sortie, en lisant les deux tuyaux **en parallèle** : vider l'un pendant que l'autre se remplit bloque le processus dès que son tampon de 64 Ko est plein.
- Les erreurs d'AppleScript sont traduites en phrases qui disent quoi faire. −1743 nomme le volet exact des réglages, et prévient qu'une mise à jour peut retirer la coche.
- Un bouton **« Ouvrir les réglages d'automatisation »** apparaît dans ce cas : une fois l'autorisation retirée, la redemander par un événement Apple ne provoque plus de dialogue — macOS refuse en silence.

**Pourquoi le volume était en retard**

Deux latences s'additionnaient. Écrire le volume passait par `osascript` : création d'un processus, chargement d'AppleScript, envoi d'un événement Apple — une bonne centaine de millisecondes à chaque mouvement du curseur. Et la relecture était un **sondage**, donc un changement fait ailleurs — touches du clavier, centre de contrôle — mettait jusqu'à une seconde à remonter.

- **CoreAudio remplace les deux.** Lire et écrire le volume est un appel direct au pilote, sans processus ni événement.
- **Un écouteur de propriété remplace le sondage.** Le système prévient dès que le volume change, quelle qu'en soit l'origine : le curseur de BUD suit les touches du clavier à l'instant.
- Le **changement de périphérique** est surveillé aussi. C'est celui qu'on oublie : brancher un casque change de sortie, et un écouteur resté attaché à l'ancienne ne dirait plus rien.
- Les sorties sans volume réglable — optique, agrégat — sont reconnues : le curseur se désactive et affiche « n/d » au lieu de faire semblant.
- AppleScript reste en **filet** pour les rares sorties que CoreAudio n'expose pas.
- Le délai d'anti-écho pendant un glissement passe de 0,8 s à 0,2 s : il était calé sur la lenteur d'AppleScript.

**Sur MusicKit.** Elle demande un compte développeur, des droits signés par Apple et un abonnement Apple Music actif. BUD est signé à la volée sur votre machine : aucune de ces trois conditions n'est remplie, et le serait-elle que MusicKit ne lit pas la lecture en cours de l'application Musique — elle sert à lire le catalogue Apple Music. L'accès direct par événements Apple est la bonne voie, et c'est celle qui est en place ; ce qui manquait, c'était de dire quand elle est bloquée.

## 24.0 — la fenêtre réparée, le courrier instantané

**Fenêtre « Raccourcis et aperçu »**

- **Les menus des pastilles ne répondaient pas**, et la cause n'était pas dans les menus. L'étiquette de statut occupait 50 à 80 points, les menus 60 à 86 : elle les recouvrait de vingt points. Posée après eux, elle était au-dessus — et un `NSTextField`, même non modifiable, reste une cible de clic. Elle avalait donc tout ce qui leur était destiné. Les deux symptômes, texte chevauché et contrôles inertes, n'en faisaient qu'un.
- Par précaution, l'étiquette ne prend plus aucun clic, quelle que soit sa position : une ligne de statut n'a rien à intercepter.
- **Les intitulés étaient tronqués** — « Disques ex… », « Focus en c… ». Quatre menus de front recevaient 113 points chacun. Deux rangées de deux leur en donnent 252, où « Disques externes » tient en entier.
- **La fenêtre passait derrière BUD.** Le panneau de BUD vit au niveau `.statusBar` ; une fenêtre ordinaire se retrouvait dessous dès qu'on rouvrait le panneau, et devenait inatteignable. C'est maintenant un `NSPanel` flottant, placé juste au-dessus, qui peut encore devenir fenêtre clé — nécessaire, car le capteur de raccourci écoute par un moniteur local, qui ne reçoit les touches que si la fenêtre a le focus.

**Courrier — le corps n'est plus pollué**

`fetchSnippet` gardait **toutes** les lignes de la réponse IMAP, y compris celle qui l'ouvre — `* 9284 FETCH (UID 9284 BODY[1]<0> {2048}` — et la parenthèse qui la ferme. La commande s'affichait donc en tête du message, et était en plus donnée à l'analyse de hameçonnage comme si c'était du texte de l'expéditeur. Les deux lignes d'encadrement sont écartées, et le cas du corps court renvoyé entre guillemets sur la même ligne est traité. Rejoué sur quatre formes de réponse réelles.

**Courrier — affichage instantané**

- **Un cache sur disque.** La boîte s'affiche immédiatement avec le dernier état connu, au lieu d'une liste vide pendant que le serveur répond. Le cache est lié au compte : changer de compte l'efface, car montrer le courrier du compte précédent serait une fuite et non une optimisation.
- **Un sondage qui coûte un aller-retour.** `STATUS INBOX (UIDNEXT UNSEEN)` dit si quelque chose a bougé sans rapatrier un seul message. Le relevé complet — session TLS, authentification, recherche, soixante en-têtes, douze corps — n'a lieu que si la réponse a changé.
- **Une synchronisation de fond** toutes les quatre-vingt-dix secondes, hors du fil principal, avec une tolérance de vingt secondes pour se grouper avec les autres réveils du système. Le courrier arrive tout seul ; « Actualiser » n'est plus obligatoire.
- La liste n'est **redessinée que si elle a changé** : repeindre soixante cartes identiques ferait sauter le défilement et perdrait la sélection pour rien.
- « Actualiser » impose le relevé complet et saute le sondage, car il doit aussi voir ce que le sondage ne détecte pas — une suppression faite depuis un autre appareil.

**Ce que ce n'est pas.** Pas du push. IMAP IDLE demanderait de tenir une connexion ouverte en permanence, de la rouvrir à chaque réveil de veille et de gérer son expiration toutes les vingt-neuf minutes. C'est faisable ; ce n'est pas fait ici, et le sondage intelligent en donne l'essentiel pour une fraction du risque.

## 23.9 — une charte, et un seul endroit d'où sortent les valeurs

**`Sources/BudDesign.swift`** — la couche de jetons dont toute l'interface hérite : espacement, rayons, rôles typographiques, durées et courbes, matières et élévations.

BUD est une application AppKit : il n'y a pas de CSS, et une feuille de style n'aurait rien à styler. Les jetons en tiennent le rôle — nommer les valeurs une fois, les employer partout — avec un avantage que le CSS n'aurait pas ici : le compilateur refuse un jeton qui n'existe pas.

**Ce qui rend la chose structurelle.** Les seize panneaux partagent six primitives : `GlassButton` (12 fichiers), `mkCard` (9), `SegmentedBar`, `HeroHeader`, `StatTile`, `ToggleRow`. Corriger la matière à ces six endroits la corrige dans Compagnon, Chat, Agents et Courrier d'un seul coup. La cohérence n'est plus à maintenir panneau par panneau.

- **Une seule fonction dessine toute surface de verre** — `drawGlass(in:radius:level:hover:tint:)` — en quatre couches toujours dans le même ordre : fond dégradé, reflet spéculaire, liseré qui s'éteint, contour de fermeture. Les intervertir donne du plastique.
- Les boutons et la barre segmentée y passent : un bouton au repos est une surface de niveau 1 qui monte au niveau 2 sous le curseur, exactement comme une carte. C'est ce partage qui évite qu'un bouton du Courrier ait l'air d'un autre matériau qu'une carte du Chat.
- **`mkCard` rend maintenant une carte qui se dessine** au lieu d'une vue dont on colorait le calque. Elle relit donc le thème à chaque affichage, et un changement de thème ne peut plus la laisser avec une couleur périmée. Les quarante appels existants n'ont pas bougé : le paramètre `alpha` est traduit en niveau d'élévation.
- **Une pointe de bleu dans les fonds.** Un gris parfaitement neutre sur fond sombre paraît sale ; deux pour cent de bleu suffisent à le rendre calme, sans qu'on puisse dire pourquoi. C'est le jeton le moins visible et le plus utile de la charte.
- **Trois durées de mouvement, pas davantage**, et des courbes asymétriques : ce qui apparaît démarre vite et ralentit, ce qui disparaît fait l'inverse. Une sortie lente donne l'impression que l'application réfléchit avant d'obéir.
- **BUD accuse réception d'un changement de mode** : il salue quand on ouvre son panneau, il tressaille quand on en ouvre un autre — seulement au changement, car rejouer l'animation sur un clic répété donnerait l'air d'une application qui n'a pas compris.
- L'écart entre deux groupes (12) est plus grand que l'écart au sein d'un groupe (8). Ces quatre points sont ce qui dit au regard quels éléments vont ensemble : la seule hiérarchie qui fonctionne sans libellé.

**[`DESIGN.md`](DESIGN.md)** — la charte écrite, versionnée avec le code qui l'applique, y compris ce qu'elle ne fait pas : elle ne reproduit pas le verre d'iOS 26, dont aucune API n'existe en AppKit sur macOS 12.

## 23.8 — matière, lisibilité, et BUD qui danse

**Lisibilité selon le thème** — un vrai défaut corrigé

- Le texte posé **sur la couleur d'accent** était du quasi-noir, quelle que soit la teinte. Les six accents d'usine sont clairs, donc cela passait — sauf que « Blanc pur » devient graphite en thème clair, et le noir sur graphite ne se lit plus. La couleur du texte se décide maintenant d'après la **luminance réelle** de l'accent, ce qui tiendra aussi pour toute teinte ajoutée plus tard.

**Affichage du stockage quand le disque est plein** — le bug que vous aviez signalé

- « 100 % » est plus large que « 7 % ». Sur un disque presque plein, la colonne de droite s'élargissait, et la barre de progression recevait alors une **largeur négative** pendant que le nom du volume passait sous le pourcentage. Trois planchers de mise en page corrigent cela, et l'étiquette de type s'efface avant le nom quand la place manque : mieux vaut savoir *quel* volume c'est que de quel *genre* il est.
- L'alerte ressemble enfin à une alerte : la capsule de l'entête et l'anneau prennent l'ambre puis le rouge, et le pourcentage de chaque volume se colore.
- Le seuil est celui que **vous** avez réglé, plus un 10 écrit en dur : annoncer « disque saturé » à 10 % quand vous avez demandé 25 revenait à ignorer le réglage.
- Le seuil n'est plus relu depuis le fichier d'état à chaque rafraîchissement et pour chaque volume : un accès disque pour un entier.

**L'heure de l'aperçu** — l'entête affichait 15:23 pendant que la pastille affichait 15:24. L'heure du titre était posée une seule fois, à l'ouverture de l'aperçu, tandis que la pastille se rafraîchissait chaque seconde. Les deux s'écrivent maintenant au même instant.

**Matière des boutons**

- Le verre d'iOS 26 n'a pas d'API en AppKit sur macOS 12, et BUD vise Monterey : on en reprend les principes à la main, sans prétendre à autre chose. Un dégradé court plutôt qu'un aplat, un **reflet spéculaire** sur la moitié haute, et un **liseré qui s'éteint vers le bas**.
- C'est le liseré qui fait le plus : un contour d'intensité constante se lit comme un trait dessiné, un contour qui s'éteint se lit comme une épaisseur. Comme AppKit ne sait pas dégrader le long d'un tracé, il est peint en quatre bandes horizontales — à cette échelle, les marches ne se voient pas.
- Les deux primitives sont **partagées**, écrites une fois : vingt reflets réglés séparément finissent par diverger, et c'est ce qui défait l'harmonie d'une interface.

**BUD danse**

- Pendant la lecture, un pas de côté et une inclinaison s'ajoutent au rebond, **du même côté et sur le même temps** : c'est leur accord qui fait la danse. Le côté alterne à chaque temps — sans cela BUD tremblerait sur place.
- Le ressort du balancement est plus mou que celui du saut, pour qu'il traîne un peu derrière le temps, comme un corps qui suit la musique.
- L'amplitude est proportionnelle à la taille : BUD danse pareil dans le notch à 34 pt et dans le panneau à 200.

**Raccourcis**

- **Plus de doublon possible** : une combinaison déjà prise est refusée à la saisie, en nommant l'action qui l'utilise. Deux actions sur la même touche, et l'une ne part jamais — laquelle dépendrait de l'ordre du tableau, ce qui est indéfendable.
- Le réglage est maintenant accessible **depuis les Réglages** et plus seulement depuis Outils. Les interrupteurs passent de trois à quatre colonnes, ce qui libère la rangée nécessaire.

## 23.7 — la boîte au complet, le volume du Mac, les pastilles au choix

**La boîte**

- **Toute la boîte** : soixante messages au lieu de huit.
- Le corps n'est rapatrié que pour les douze premiers. Au-delà, il se charge **à l'ouverture** du message : soixante allers-retours de 8 Ko chacun auraient fait attendre une minute avant le premier affichage. Le corps chargé est conservé — y revenir ne redemande rien.
- Ce chargement ouvre la boîte en `EXAMINE` et non `SELECT` : **en lecture seule**, pour qu'ouvrir un message ne le marque pas comme lu à votre insu.
- Par la passerelle Mail.app, la limite reste à vingt : AppleScript n'a pas de chargement différé, chaque message coûte son corps dans la même réponse.

**Classement par type**, façon Mail : Principal, Transactions, Mises à jour, Promotions — avec « Tous » en premier et sélectionné par défaut, parce qu'un classement qui cache du courrier dès l'ouverture serait un piège.

- Le signal décisif n'est **pas dans l'objet** mais dans les en-têtes : `List-Unsubscribe`, `List-Id`, `Precedence`. Un message qui porte un lien de désabonnement est un envoi en masse — l'expéditeur le déclare lui-même et n'a aucun intérêt à mentir, contrairement à un objet, qu'on écrit pour attirer l'œil.
- Une transaction prime sur tout : une confirmation de commande part souvent d'une plateforme qui ajoute un lien de désabonnement, et la ranger en promotions ferait perdre la seule trace d'un achat.
- Règles rejouées en Python sur dix-huit cas réalistes : 18 sur 18 bien rangés, « J'ai bien reçu ton message » compris, qui reste au principal.
- Le type s'affiche en petit sur chaque ligne : on voit pourquoi un message est là où il est.

**Sélection multiple** — bouton *Sélection*, puis une case prend la place de chaque pastille d'initiales, exactement à son emplacement pour que la colonne de texte ne bouge pas. *Supprimer* agit alors sur tout ce qui est coché, en une seule commande IMAP, après confirmation.

**Le lecteur**

- **Le volume du Mac**, enfin, avec sa coupure du son. Jusqu'ici le curseur réglait `sound volume`, le niveau de Musique dans le mélangeur — pas `output volume`, celui des touches du clavier. Baisser l'un n'agit pas sur l'autre, et chercher pourquoi « le volume ne fait rien » quand c'est l'autre qui est à zéro peut durer longtemps. Les deux sont là, nommés.
- Monter le son d'un Mac coupé le rallume : sinon le curseur bouge et rien ne sort.
- Un vrai bouton **Arrêt**, distinct de Pause : Musique revient au début du morceau, ce que la pause ne fait pas.
- Le bouton central montre l'action à venir et non l'état présent — pause pendant la lecture, lecture à l'arrêt.
- Le volume du Mac reste réglable **même Musique fermée** : il ne dépend pas d'elle, et c'est souvent là qu'on le cherche.

**Les pastilles de l'aperçu**

- Les quatre capsules sous la salutation étaient figées et décoratives. Elles sont maintenant **au choix** parmi dix — espace libre, disques externes, agents, focus, heure, batterie, courrier non lu, prochain rappel, lecture en cours, mémoire libre.
- **Teintées** chacune de sa couleur, et **cliquables** : un clic ouvre le panneau correspondant. Celle qu'on survole s'éclaire de sa propre teinte, ce qui dit qu'elle se clique sans ajouter un libellé.
- Les rectangles sont mémorisés au dessin plutôt que recalculés pour le clic : une mise en page faite deux fois, c'est deux occasions de diverger.
- Le réglage vit dans la fenêtre *Raccourcis et aperçu*, avec les raccourcis clavier.

## 23.6 — lire, balayer, dicter

**Lire un message en entier**

- Un troisième mode, **Lecture** : en-tête avec la pastille de l'expéditeur, son adresse, la date écrite en entier, le verdict d'analyse et les pièces jointes — puis le corps, sélectionnable, avec un interligne large.
- Aucun aller-retour réseau de plus : le corps était **déjà rapatrié et décodé** au relevé de la boîte (8 Ko, guillemets-imprimables et base64 défaits) et ne servait qu'à citer un message en réponse. Il suffisait de le présenter.
- Beaucoup de courriels n'ont qu'une version HTML. BUD n'en fait pas un rendu : il en **extrait le texte**, en transformant d'abord les balises de bloc en sauts de ligne — sans quoi tout se recollerait en un seul paragraphe — puis retire les scripts, les balises et les entités.
- Un clic sur une ligne ouvre le message. Lire est ce qu'on veut faire d'un courriel ; viser un onglet pour y arriver serait étrange.

**Balayage**

- **Vers la gauche : supprimer.** Rouge, avec une corbeille, et une confirmation — un balayage est vite fait sans le vouloir.
- **Vers la droite : répondre.** Bleu, et la réponse s'ouvre directement : répondre ne détruit rien.
- La carte glisse, le fond coloré reste dessous, la couleur s'affirme au passage du seuil. Retour élastique dans tous les cas.
- Un trackpad n'envoie pas de « geste de balayage » mais des événements de défilement : la direction est décidée **une fois**, au début du geste, et tenue jusqu'au relâchement. Arbitrer à chaque événement ferait sauter la carte entre défilement et balayage au moindre tremblement. Le défilement vertical de la liste reste intact, et une molette de souris ne balaie pas.
- Le sens suit le **doigt**, pas le réglage. AppKit applique déjà « défilement naturel » à `scrollingDeltaX` : sans défaire cette inversion, un balayage vers la gauche aurait déclenché l'action inverse chez qui a désactivé ce réglage.
- Rien n'est effacé : le message va à la **corbeille du compte**, d'où il se reprend. Le dossier est demandé au serveur par son rôle `\Trash`, car son nom est localisé.

**Couleur**

- Une **pastille d'initiales** par expéditeur, de teinte tirée de son adresse : le même correspondant garde sa couleur d'une session à l'autre, et on le reconnaît avant d'avoir lu son nom. Douze teintes discrètes plutôt qu'une roue continue, où deux adresses voisines donneraient deux couleurs indiscernables.
- La pastille de non-lu devient un **écusson sur le disque**, avec un liseré sombre pour s'en détacher.
- Les icônes des outils sont **teintées par groupe** — indigo, ambre, orange, turquoise, bleu, violet — sans toucher à la lisibilité des titres.

**L'heure comme sur un iPhone**

- Heure en gras à gauche de la barre repliée, date du jour à sa droite en plus discret. Chiffres à largeur fixe, sinon l'heure tremblerait à chaque minute : un « 1 » est plus étroit qu'un « 8 ».

**Le chat sait faire plus**

- Batterie, adresse IP et réseau, verrouillage de l'écran, veille écran, apparence claire ou sombre, capture d'écran, compte à rebours, recherche web.
- **Et il calcule** : « 23 × 7 », « (120 + 80) / 4 », « 20 % de 480 ». L'évaluateur est écrit à la main — descente récursive sur quatre niveaux de priorité — et non confié à `NSExpression`, qui sait instancier des classes et appeler des méthodes par leur nom : lui passer une chaîne venue du champ de saisie serait lui donner les clés de l'application pour additionner deux nombres.
- Un chiffre **et** un opérateur sont exigés avant de répondre par un calcul, sinon « mes 5 mails » deviendrait un résultat.

**Raccourcis au choix**

- Les dix raccourcis sont réglables dans leur propre fenêtre : on clique, on tape la combinaison, Échap annule.
- Un raccourci sans ⌘, ⌃ ni ⌥ est **refusé** : il intercepterait la frappe ordinaire dans toutes les applications.
- Le capteur installe un moniteur **local**, retiré dès la capture finie — un moniteur global avalerait les touches de tout le système pendant l'enregistrement.
- Stockés dans un dictionnaire indexé par action : ajouter une action ne demande aucune migration, et ce qui manque retombe sur l'usine.

**Dictée, sur l'appareil**

- Un micro à côté du champ du chat. Le texte s'écrit au fil des mots, et part quand vous vous arrêtez de parler.
- `requiresOnDeviceRecognition` est posé, **et vérifié** : la documentation d'Apple précise que le drapeau n'est honoré que si `supportsOnDeviceRecognition` est vrai. Si ce Mac ne sait pas reconnaître le français hors ligne, BUD **refuse la dictée et dit pourquoi**, plutôt que d'envoyer silencieusement votre voix aux serveurs d'Apple.
- Le format d'entrée est vérifié avant de poser la prise audio : `installTap` lève autrement une exception Objective-C que Swift ne rattrape pas, et l'application s'arrêterait net.

**Outillage**

- `Tools/braces.py` : un analyseur lexical Swift qui compte vraiment les accolades — interpolations `\(…)`, chaînes multilignes, chaînes brutes, commentaires de bloc imbriqués. Le contrôle par expressions régulières donnait de fausses alertes dès qu'une interpolation contenait une parenthèse.

## 23.5 — lisibilité du courrier, remise en ordre des outils

**Le courrier**

- **Trois lignes par message** au lieu de deux : expéditeur, objet, et enfin un **aperçu du corps**. Le texte était déjà récupéré — il servait à citer le message dans une réponse — mais la liste ne le montrait jamais.
- **Les colonnes s'alignent.** La pastille de non-lu décalait le texte de 12 pt vers la droite : un message lu et un non-lu ne commençaient pas à la même abscisse, et la colonne ondulait d'une ligne à l'autre. La pastille garde maintenant sa place, occupée ou non.
- **Les dates deviennent lisibles.** `String(date.prefix(17))` coupait l'en-tête au caractère près, au milieu d'un mot dès que le fuseau s'écrivait autrement. La date est analysée puis réécrite comme dans un logiciel de courrier : l'heure aujourd'hui, « hier », le jour et le mois cette année. L'analyse se fait en locale POSIX — un Mac en français ne reconnaît ni « Sun » ni « Nov » — et l'affichage suit la langue du système.
- **L'objet occupe toute la largeur.** Il héritait de la largeur réservée à la date et au verdict, qui ne concernent que la première ligne, et se trouvait tronqué pour rien.
- L'interligne était de 1 pt entre l'expéditeur et l'objet, avec 7 pt perdus en haut et en bas. Les trois lignes descendent maintenant d'un pas régulier.
- La passerelle Mail.app rapporte l'aperçu elle aussi, **coupé à 200 caractères du côté d'AppleScript** : un message de plusieurs mégaoctets n'a pas à traverser la sortie d'`osascript` pour qu'on n'en garde qu'une ligne.
- La carte d'analyse **reste en place** même sans sélection : elle apparaissait et disparaissait au clic, et le bas du panneau sursautait.
- Les deux modes — Boîte et Rédiger — partagent désormais le même cadre, bord haut et bord bas : la bascule ne décale plus rien.

**Les outils**

- Quatre groupes titrés — Recherche, Système, Applications, Capture d'écran — là où un seul des quatre portait un intertitre.
- Un seul rythme vertical. Les rangées mesuraient 42, 44 et 48 pt selon l'endroit ; les positions, calculées une à une, se contredisaient. Elles descendent maintenant d'un pas constant, donc elles ne peuvent plus diverger.
- Le trou de 60 pt au-dessus du pied est comblé.
- **Une seule zone de compte rendu** au lieu de deux étiquettes concurrentes — l'une sous les outils système, l'autre sous la capture. Apparence basculée, adresse IP, application ouverte, capture enregistrée : tout arrive au même endroit, dans une carte qui le distingue des boutons.

## 23.4 — la pochette

- **La pochette de l'album s'affiche** : en grand dans le panneau Musique, et en vignette de 18 pt dans le notch replié, à côté des barres de l'égaliseur et du titre défilant. En pause, elle reste mais s'assombrit — l'album ne change pas parce que la lecture s'arrête.
- Un morceau sans pochette, une radio, un flux : une note de musique tient la place, et BUD ne redemande pas l'export à chaque sondage.
- L'export passe par le `raw data` de l'illustration, écrit dans un fichier puis relu : l'image ne traverse jamais la sortie standard d'`osascript`. L'écriture a lieu **hors** du bloc `tell application "Music"`, car `open for access` appartient aux Standard Additions et Music publie son propre verbe `open` — à l'intérieur, c'est le sien qui gagnait.
- Le fichier est écrit dans `Application Support`, pas sur le Bureau : un dossier protégé aurait fait surgir une demande d'autorisation pour `osascript`.
- Le script renvoie la piste qu'il a réellement lue, et non celle qu'on croyait lui demander : si le morceau change pendant l'export, la pochette est rangée sous la bonne clé au lieu de rester collée au suivant.
- Un seul export par morceau, partagé par le notch et le panneau : les appelants simultanés sont servis par le même aller-retour.
- `persistent ID` identifie le morceau ; à défaut — radio, flux — le couple titre/artiste/album en tient lieu. Le champ est lu à part, pour qu'un identifiant absent ne fasse pas perdre les huit autres propriétés.

## 23.3 — mise à jour intégrée

- **Empreinte vérifiée.** BUD télécharge le `SHA256.txt` publié avec la release, retrouve la ligne de son archive et recalcule le SHA-256 du fichier reçu, par tranches de 1 Mo. Une empreinte qui diffère interrompt tout : un téléchargement abîmé ne s'installe pas. Si la release ne publie aucune empreinte, l'installation continue mais le dit — « intégrité non vérifiée ».
- **Version du paquet contrôlée** : l'`Info.plist` de l'archive doit annoncer la version attendue. Sans ce contrôle, une release mal assemblée réinstallerait l'ancienne version en boucle.
- **Barre de progression réelle** dans la carte « À propos ». Elle se remplit pendant le téléchargement, et passe en navette va-et-vient pour les étapes de durée inconnue — vérification de l'empreinte, décompression — plutôt que d'inventer un pourcentage.
- La progression n'est remontée qu'au changement de pourcentage entier : la notification KVO se déclenche des centaines de fois par seconde, et l'interface redessinait pour rien.
- L'archive est mise à l'abri dès réception : le fichier temporaire d'URLSession est supprimé dès le retour du bloc de complétion, ce qui faisait disparaître le téléchargement avant même sa vérification.
- Rien ne bloque le fil principal : téléchargement, empreinte, décompression et échange de paquets se déroulent en arrière-plan. BUD reste utilisable pendant l'opération.

## 23.2

- Corrige `SHA256.txt`, qui ne contenait que des noms de fichiers. Le `sed 's|.*/||'` destiné à retirer le chemin était glouton et avalait l'empreinte avec lui. Les empreintes sont maintenant calculées depuis le dossier, sans chemin à nettoyer, et la publication échoue si le fichier ne contient pas de ligne d'empreinte valide — un fichier qui a l'air de garantir quelque chose sans rien garantir est pire qu'absent.
- Le fichier publié avec la v23.1 est donc erroné ; cette version le remplace.

## 23.1

- **Les releases GitHub deviennent le canal de mise à jour.** Le bouton télécharge l'archive de l'application, remplace le paquet et redémarre BUD. Il n'ouvre plus de page web. Une confirmation précède toujours le remplacement, et un troisième bouton permet de lire les notes d'abord.
- **Binaire universel.** Les machines GitHub sont en arm64 ; un installeur compilé tel quel ne démarrerait pas sur un Mac Intel. `build.sh --universal` compile les deux architectures depuis la même machine et les fusionne avec `lipo`. La CI vérifie que les deux tranches sont présentes avant de publier.
- **Garde-fou à l'installation** : BUD lit `lipo -archs` sur le binaire téléchargé et refuse une version qui ne contient pas son architecture, plutôt que de se faire tuer au lancement sans explication.
- **Remplacement réversible** : une application ne peut pas se réécrire pendant qu'elle tourne. Un script attend la fin de BUD, échange les paquets, et restaure l'ancien si le nouveau ne démarre pas.
- La publication se déclenche sur un changement de `budVersion` dans `Sources/BudCore.swift` — pas de tag à créer à la main. Trois fichiers sont joints : le `.dmg` à glisser, le `.zip` que l'updater consomme, et l'installeur par les sources, plus les empreintes SHA-256.
- L'API des releases est désormais la source de vérité : la release porte le numéro et les installeurs, il n'y a plus de fichier de version à tenir en parallèle. `version.json` reste accepté comme canal personnalisé.

## 23.0

- **Capture d'écran** — tout l'écran, une fenêtre, ou une sélection, vers le Bureau ou le presse-papiers. BUD délègue à `screencapture`, l'outil du système, qui sait déjà gérer les écrans multiples, le Retina et l'espace colorimétrique. Le notch se replie avant la prise, sinon il figurerait sur chaque capture. Une image de moins de 4 Ko trahit l'autorisation « Enregistrement de l'écran » manquante : BUD le dit au lieu de laisser un fichier noir sur le Bureau.
- **Courrier en deux modes** — *Boîte* et *Rédiger* se partageaient 570 pt et se retrouvaient tous deux à l'étroit. Chacun occupe maintenant toute la hauteur : la liste passe de 174 à 274 pt, le corps du message de 70 à 294 pt. « Répondre » bascule en rédaction, l'envoi réussi ramène à la boîte.
- **Musique recentrée sur Apple Music.** Spotify et surtout Alexa sont retirés : Amazon n'expose aucune interface locale sur macOS, et le piloter par les touches média d'un lecteur web était un bricolage qui réclamait l'autorisation Accessibilité pour un résultat imprévisible.
- Contrôle enrichi : barre de progression, position et durée, recul et avance de 15 s, curseur de volume, lecture aléatoire, répétition (aucune, tout, ce titre). Un seul aller-retour AppleScript rapporte l'état complet, chaque propriété lue dans son propre `try`.
- **BUD danse pendant la lecture.** Le notch replié montre le titre défilant à la place de l'heure, avec quatre barres d'égaliseur, et le personnage prend le rythme par impulsions dans ses ressorts. Honnêteté : macOS n'expose aucun niveau audio en sortie sans capturer le flux, ce que BUD ne fait pas — le rythme est régulier et synthétique, c'est un signe de vie, pas une mesure du morceau.
- Le sondage de lecture ne coûte rien quand Musique est fermée : le test d'exécution passe par `NSWorkspace`, sans lancer de processus.

## 22.0

- **Compilation réparée.** Les versions 20 et 21 appelaient `swiftc` par son chemin résolu (`xcrun --find swiftc`) au lieu de passer par `xcrun`. Or c'est `xcrun` qui positionne `SDKROOT` : sans lui le compilateur échouait sur `unable to load standard library`. Toutes les compilations repassent par `xcrun --sdk macosx swiftc`.
- Repli sur le `swiftc` du PATH si `xcrun` est muet, puis sur un Xcode complet si la chaîne ne compile rien.
- Un SDK illisible n'est plus diagnostiqué comme « antérieur à Big Sur » : seul un numéro réellement inférieur à 11 déclenche ce verdict.

## 21.0 — courrier

- **Répondre.** Objet préfixé, corps cité, et reprise du `Message-ID` en `In-Reply-To` et `References` pour que la réponse se range dans le fil. Si le `Reply-To` diverge du `From`, BUD garde le `From` : c'est la manœuvre employée pour détourner une réponse.
- **Analyse de hameçonnage locale** (`Sources/BudGuard.swift`) — SPF, DKIM et DMARC lus dans les en-têtes, puis usurpation de nom affiché, marque citée sans le domaine qui va avec (29 marques françaises), punycode, alphabets mélangés, lien affichant un domaine et menant à un autre, adresse IP brute, pièce jointe exécutable, double extension, macros, inversion d'écriture, vocabulaire d'urgence. Aucun réseau, aucun modèle de langage.
- **Quarantaine IMAP** par `UID MOVE`, avec repli copie puis purge. Le dossier indésirable est demandé au serveur par son rôle `\Junk`, car son nom est traduit.
- **Analyse des téléchargements** : formes dangereuses repérées par BUD, verdict de signature délégué à Gatekeeper. Les fichiers partent à la corbeille, jamais à la destruction.
- Boîte de réception refaite : huit derniers messages lus ou non, lignes cliquables, liseré de verdict, trombone, trois compteurs.
- La veille annonce « Message dangereux » dans le notch avant ouverture.

## 20.0

- Préflight des outils de développement : outils sélectionnés, SDK, cible, affichés avant de compiler. Arrêt net avec les commandes de remède si le SDK est antérieur à macOS 11.
- Le diagnostic s'exécute **avant** toute suppression : un échec laisse l'installation précédente intacte. La 19 effaçait `BUD.app` puis échouait.
- Sondage de l'orthographe de la cible (`macos12.0`, puis `macosx12.0`, puis `MACOSX_DEPLOYMENT_TARGET`).

## 19.0 — Monterey à Sequoia

- Signature ad hoc du paquet : **obligatoire pour exécuter du arm64**.
- `-swift-version 5` explicite, pour qu'une chaîne Swift 6 ne bascule pas en concurrence stricte.
- Écouteur OAuth restreint à `127.0.0.1` — durcissement de sécurité, non une exigence de macOS 15 : d'après la note technique TN3179 d'Apple, accepter une connexion TCP entrante ne demande aucune autorisation « Réseau local ». Avec repli si le port résolu revient à zéro.

## 18.0

- Troisième habillage **Métal** : tête de robot, coque ardoise, cadre argenté, écran facial sombre, yeux carrés lumineux prenant la couleur d'accent. Sélecteur à trois voies dans Compagnon → Habillage.

## 17.0

- Nouveau personnage : squircle blanc, joues pastel, bouche en « O ». Six humeurs, ressorts amortis en exponentielle, ombre au sol réactive. Second habillage nacré-or.

## 16.0

- Appairage Gmail **par téléphone** : QR code dessiné par Core Image, mot de passe d'application ou OAuth consenti sur le téléphone. Le *device flow* de Google n'accepte pas les scopes Gmail, d'où ces deux voies.

## 15.0 et avant

Notch à quatre états, rangement par glisser-déposer, tableau de bord de stockage, nettoyage, focus, notes, snippets, presse-papiers, agents IA, chat local, rappels avec alarme, musique, courrier, thèmes et accents, vérification de mise à jour animée.
