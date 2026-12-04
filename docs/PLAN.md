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
| Installation | Sideloadly sur le PC, compte Apple gratuit d'abord | Payer seulement si la vidéo l'exige |
| Réponses | Courtes, sans mise en forme, dans ta langue | Elles sont lues à voix haute |
| Code repris | Idées et morceaux de VisionClaude (MIT), crédités ; kit Meta en dépendance, pas copié | Licences respectées |

## Phases

### Phase 0 — Dépôt (2026-12-04)
- Dépôt public, ce plan, licence MIT, crédits, `.gitignore`.
- Contrôle de secrets (gitleaks) avant chaque commit.

### Phase 1 — Serveur PC
- Serveur MCP « channel » : reçoit les questions de l'appli, les pousse dans Claude Code,
  renvoie les réponses. Relais des demandes de permission prêt côté serveur.
- WebSocket sur 127.0.0.1, jeton, identité Tailscale, nettoyage des vieilles photos.
- Un « faux téléphone » (script) pour tester sans iPhone.
- **Fini quand :** les tests automatiques passent (faux Claude + faux téléphone), puis un
  vrai Claude Code lancé par toi répond au faux téléphone.

### Phase 2 — Appli iPhone v0
- Caméra des lunettes (kit Meta) et caméra du téléphone en secours.
- Reconnaissance vocale, voix d'Apple, réglages (adresse + jeton dans le trousseau).
- Fabrication automatique sur GitHub : chaque commit produit une IPA téléchargeable.
- **Fini quand :** la fabrication GitHub réussit et l'IPA est téléchargeable.

### Phase 3 — Premier essai réel (avec toi)
- Installation par Sideloadly, mode développeur de l'iPhone, connexion aux lunettes.
- On mesure : compte Apple gratuit suffisant ? marche avec l'iPhone verrouillé ? délai de
  réponse ?
- **Fini quand :** une question posée dans les lunettes reçoit une réponse à voix haute.

### Phase 4 — Mains libres
- Permissions par la voix (relais déjà prévu par Claude Code).
- Déclencher sans toucher le téléphone : toucher ou bouton des lunettes (« Inputs » du kit
  Meta) ou « Hey Meta » (« Voice Invocations »), à vérifier.
- Jumelage par code QR (adresse + jeton) au lieu de les taper.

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

- Le compte Apple gratuit accepte-t-il la permission « Hotspot » dont la vidéo des lunettes
  a besoin ? Réponse au premier essai.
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
