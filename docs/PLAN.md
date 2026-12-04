# Plan — glasses-channel

Écrit le 2026-12-04. Mis à jour à chaque fin de phase.

## Le but

Parler à Claude Code, qui tourne sur ton PC à la maison, à travers tes Ray-Ban Meta, de
n'importe où (LTE ou Wi-Fi). Tu poses une question à voix haute, Claude voit ce que tu
regardes, te répond à voix haute dans les lunettes, et peut utiliser tes outils
(fichiers, courriels, etc.).

## Comment ça marche

```
Lunettes Ray-Ban Meta
  caméra, micros, haut-parleurs
        │  lien direct (Wi-Fi des lunettes + Bluetooth), kit Meta
        ▼
iPhone : appli Glasses Channel
  écoute ta question, prend une photo, lit la réponse à voix haute
        │  internet (LTE ou Wi-Fi), dans ton réseau privé Tailscale, HTTPS
        ▼
PC Windows : tailscale serve  →  serveur glasses-channel (127.0.0.1 seulement)
        │  MCP « channel » (stdio)
        ▼
Claude Code (ton abonnement), avec tes outils
```

Une question, étape par étape :

1. Tu parles. L'iPhone transforme ta voix en texte (reconnaissance vocale d'Apple, sur le
   téléphone) et détecte la fin de ta phrase.
2. L'appli prend **une** photo avec les lunettes au moment de la question. Pas de vidéo
   envoyée à Claude : ça coûterait cher et n'aiderait pas.
3. L'appli envoie texte + photo au PC par Tailscale.
4. Le serveur du PC enregistre la photo dans un dossier local et pousse la question dans la
   session Claude Code (notification `notifications/claude/channel`).
5. Claude ouvre la photo, réfléchit, utilise tes outils au besoin, puis répond avec l'outil
   `reply` du serveur.
6. Le serveur renvoie la réponse à l'appli, qui la lit à voix haute dans les lunettes.
7. Si Claude veut faire une action qui demande ta permission, la demande arrive dans les
   lunettes : tu réponds « oui » ou « non » à voix haute (phase 4).

## Décisions prises

| Sujet | Décision | Pourquoi |
|---|---|---|
| Cerveau | Claude Code sur ton PC | Compris dans ton abonnement, accès à tes outils |
| Accès à distance | Tailscale (`tailscale serve`, HTTPS du réseau privé) | Déjà installé et relié ; rien d'exposé sur internet |
| Sécurité | 3 verrous : écoute sur 127.0.0.1 seulement ; identité Tailscale vérifiée ; jeton secret jamais servi par HTTP | Corrige les deux failles de VisionClaude |
| Serveur | Node 24 + TypeScript, SDK MCP 1.32.x | Bun n'est pas installé ; Claude Code refuse les channels qui négocient la révision MCP 2026-07-28, et 1.32.x négocie 2025-11-25 |
| Appli | SwiftUI, kit Meta 1.1.0, mode développeur Meta | Pas besoin d'enregistrer l'appli chez Meta |
| Fabrication | Mac GitHub (macOS 26, Xcode 26.6), projet généré par XcodeGen, IPA non signée | Pas de Mac ici ; gratuit pour un dépôt public |
| Installation | Compte Apple gratuit seulement, pas de réinstallation à la main (décision du 2026-12-04) | Pas de 99 $/an ; le renouvellement aux 7 jours doit être automatique (AltServer sur le PC, à vérifier) |
| Réponses | Courtes, sans mise en forme, dans ta langue | Elles sont lues à voix haute |
| Code repris | Idées et morceaux de VisionClaude (MIT), crédités ; kit Meta en dépendance, pas copié | Licences respectées |

## Phases

### Phase 0 — Dépôt — faite (`c1cb8ad`, 2026-12-04)
- Dépôt public, ce plan, licence MIT, crédits, `.gitignore`.
- Contrôle de secrets (gitleaks) avant chaque commit.

### Phase 1 — Serveur PC — faite (`d853cd5`, 2026-12-04)
- 20 tests passent (faux Claude Code + faux téléphone) ; la faille « Host: localhost » de
  VisionClaude, réintroduite exprès, fait échouer le test qui la vise.
- Tailscale : certificats HTTPS activés, `tailscale serve` en place ; depuis le PC, l'adresse
  `https://<pc>.<réseau>.ts.net` refuse sans jeton (401) et accepte avec jeton + ton compte.
- Essais réels (2026-12-04) : Safari sur l'iPhone ouvre `/health` par Tailscale ; un vrai
  Claude Code a répondu au faux téléphone, texte puis photo (« Tasse quarante-sept »).
- Corrigé ensuite (`1068621`) : une permission réglée au terminal restait « en attente » et
  aurait été reposée au téléphone ; une réponse de Claude la ferme maintenant.
- Pas encore vérifié avec le vrai Claude Code : répondre « oui » depuis le téléphone (la
  permission a été accordée au terminal ; testé seulement avec un faux Claude Code).
- Règle `Read(~/.glasses-channel/inbox/**)` ajoutée aux réglages Claude Code globaux : les
  photos s'ouvrent sans demander (vérifié avec une 2e photo).

### Phase 2 — Appli iPhone v0 — faite (`7d89637` → `1141bd7`, 2026-12-04)
- Caméra des lunettes (kit Meta), photo seule des lunettes en secours, caméra du téléphone.
- Reconnaissance vocale, voix d'Apple, permissions par « oui » / « non », section Diagnostic.
- Jumelage par code QR : `npm run pair` affiche un code ; l'appareil photo de l'iPhone ouvre
  l'appli, qui remplit l'adresse et le jeton.
- `protocol/examples.json` : un exemple de chaque message ; les tests du serveur ET de l'appli
  le vérifient.
- Fabrication GitHub : tests de l'appli sur iPhone simulé, puis IPA dans `ios-latest`.
- Jamais lancée sur un vrai iPhone : compile ≠ marche.

### Phase 3 — Premier essai réel (avec toi) — attend un câble USB
- PC : iTunes, iCloud (apple.com) et AltServer ; installateurs vérifiés dans
  `Téléchargements\altstore-setup`. AltStore s'installe sur l'iPhone par câble la 1re fois.
- PC portable : laisser branché. Couvercle fermé = rien sur secteur, veille sur batterie ;
  jamais de veille par inactivité (vérifié dans le profil d'alimentation).
- On mesure : compte Apple gratuit suffisant ? marche avec l'iPhone verrouillé ? délai de
  réponse ?
- **Fini quand :** une question posée dans les lunettes reçoit une réponse à voix haute.

### Phase 4 — Mains libres
- Permissions par la voix (relais déjà prévu par Claude Code).
- Déclencher sans toucher le téléphone : toucher ou bouton des lunettes (« Inputs » du kit
  Meta) ou « Hey Meta, start … » (« Voice Invocations »). Les deux sont expérimentaux et
  demandent d'activer l'appli dans le Wearables Developer Center.

### Phase 5 — Optionnelle
- Repli direct sur l'API Claude quand le PC est éteint (clé API payée à l'usage).

## Ce que toi tu dois faire

1. **Meta** (le plus tôt possible : la vérification devient obligatoire le 9 décembre)
   1. Créer un compte sur le Wearables Developer Center : <https://wearables.developer.meta.com/>
   2. Accepter les règles, créer une « organisation » (juste toi).
   3. Vérifier ton identité : pièce d'identité avec photo + selfie en direct.
   4. Relier ton compte Meta perso (Team → Members → Connect).
   5. Dans l'appli Meta AI : Réglages → Infos sur l'appli, toucher 5 fois le numéro de
      version, activer le mode développeur.
2. **Tailscale** : activer « HTTPS Certificates » dans la console (page DNS). À savoir : le
   nom de la machine et du réseau Tailscale apparaissent alors dans les registres publics
   de certificats.
3. **PC** (fin de phase 1) : lancer Claude Code avec le channel, avec la commande donnée dans
   le README, et accepter l'avertissement « développement local ».
4. **iPhone** (phase 3) : installer Sideloadly sur le PC, brancher l'iPhone, activer le mode
   développeur de l'iPhone (Réglages → Confidentialité et sécurité).

## Inconnues

- **Caméra des lunettes avec un compte Apple gratuit : probablement non.** Le tableau des
  capacités d'Apple ne donne ni « Hotspot » ni « Access WiFi Information » aux comptes
  gratuits, et le kit Meta en a besoin pour la vidéo (Wi-Fi des lunettes). Non testé : la
  phase 3 le dira. Sans elle : micro et haut-parleurs des lunettes (Bluetooth) quand même,
  et photo prise avec le téléphone.
- Renouvellement automatique aux 7 jours (AltServer pour Windows, même Wi-Fi que le PC) :
  à vérifier ; SideStore est écarté (son VPN entre en conflit avec Tailscale).
- L'appli continue-t-elle avec l'iPhone verrouillé dans la poche ? La doc de Meta ne le dit
  pas.
- Le portail Meta est-il ouvert au Canada ? Probable (lunettes et Meta AI vendues ici).
- Les channels de Claude Code sont un aperçu de recherche : ça peut changer. Le mode
  « développement » demande une confirmation à chaque lancement.
- Délai de réponse réel : quelques secondes attendues, à mesurer.

## Règles du dépôt (public)

- Jamais dans le code : jeton, adresse ou nom Tailscale, nom de machine, numéro de
  téléphone, courriel perso. Tout ça reste dans `%USERPROFILE%\.glasses-channel\` sur le PC
  et dans le trousseau de l'iPhone.
- gitleaks avant chaque commit.
