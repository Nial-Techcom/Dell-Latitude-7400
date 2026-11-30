# Dell Latitude 7400 — lecteur d’empreintes

Configuration adaptée au PC vérifié avec Remote Desktop Commander :

- Modèle : Dell Latitude 7400
- Système : Debian GNU/Linux 13 (Trixie), amd64
- Lecteur : Broadcom 58200 / ControlVault 3, identifiant USB `0a5c:5843`

Le capteur n’est pas dans la liste standard des lecteurs pris en charge par libfprint. Les seuls paquets Debian `fprintd` et `libpam-fprintd` ne suffisent donc pas. Le script prépare le pilote Broadcom OEM et la version TOD de libfprint qui correspond à la version Debian installée.

## Installation

Depuis un terminal, après avoir téléchargé ou cloné ce dépôt :

```bash
sudo bash installation.sh
```

Le script vérifie d’abord le modèle, Debian 13 et l’identifiant du capteur. Il demande ensuite une confirmation avant d’installer les dépendances de compilation et les paquets Debian. Il récupère le pilote Broadcom depuis Launchpad, construit une version TOD de libfprint correspondant exactement aux paquets présents, puis prépare son lancement avec fprintd.

Redémarre fprintd pour charger la configuration ajoutée :

```bash
sudo systemctl restart fprintd
```

Après cela, inscris ton doigt comme utilisateur normal :

```bash
fprintd-enroll -f right-index-finger "$USER"
fprintd-verify "$USER"
```

Le premier accès au capteur peut mettre à jour le micrologiciel du ControlVault. Branche le PC au secteur et ne l’éteins pas pendant cette opération. Le script n’inscrit pas d’empreinte et n’active pas l’authentification PAM automatiquement. L’inscription est faite localement par fprintd; le script et le dépôt n’envoient pas de données biométriques à GitHub.

Quand l’inscription et la vérification fonctionnent, active l’authentification par empreinte :

```bash
sudo pam-auth-update --enable fprintd
```

Teste ensuite `sudo` dans un nouveau terminal en gardant ta session actuelle ouverte. Garde ton mot de passe : il reste nécessaire pour les opérations de secours.

## Mises à jour et protection de Debian

Le script est conçu pour laisser les paquets Debian intacts :

- les bibliothèques personnalisées restent dans `/opt/dell-latitude-7400-fprint/` ; il ne remplace aucun fichier dans `/usr/lib` ou `/usr/libexec` ;
- il n’ajoute pas de dépôt APT et ne met aucun paquet en attente ;
- le lanceur compare les versions de `fprintd` et `libfprint-2-2` avec celles utilisées pour construire le pilote ;
- si une mise à jour change l’une de ces versions, ou si une dépendance du pilote manque, il démarre fprintd avec les bibliothèques Debian standard au lieu de charger la bibliothèque personnalisée.

Après une telle mise à jour, Debian continue d’utiliser ses paquets habituels, mais l’empreinte peut ne plus fonctionner. Relance alors `installation.sh` pour construire une version compatible. Si la version TOD correspondante n’est pas disponible, le script s’arrête sans remplacer la configuration active.

Comme tout pilote tiers, cette méthode ne peut pas garantir la compatibilité avec toutes les futures versions. Le contrôle de versions sert à faire échouer le pilote d’empreinte de façon isolée plutôt qu’à faire charger à Debian une bibliothèque incompatible. L’authentification PAM reste désactivée tant que tu ne l’actives pas toi-même après les essais.

## Retirer cette configuration

Désactive d’abord PAM si tu l’avais activé :

```bash
sudo pam-auth-update --disable fprintd
```

Puis supprime le fichier de configuration fprintd ajouté par le script et recharge systemd :

```bash
sudo rm -f /etc/systemd/system/fprintd.service.d/10-dell-latitude-7400-tod.conf
sudo rm -f /etc/udev/rules.d/60-dell-latitude-7400-broadcom.rules
sudo systemctl daemon-reload
sudo systemctl restart fprintd
```

Les bibliothèques versionnées peuvent ensuite être supprimées de `/opt/dell-latitude-7400-fprint/`. Les fichiers de micrologiciel copiés dans `/var/lib/fprint/fw/` sont conservés; si nécessaire, restaure la sauvegarde indiquée à la fin de l’installation. Une mise à jour déjà écrite dans le ControlVault reste dans le lecteur.

## Références

- [Périphériques pris en charge par libfprint](https://fprint.freedesktop.org/supported-devices.html)
- [Paquet libfprint de Debian Trixie](https://packages.debian.org/trixie/libfprint-2-2)
- [Paquet fprintd de Debian Trixie](https://packages.debian.org/trixie/fprintd)
- [Pilote Broadcom TOD publié sur Launchpad](https://git.launchpad.net/libfprint-2-tod1-broadcom)
- [Branche libfprint avec prise en charge TOD](https://gitlab.freedesktop.org/3v1n0/libfprint)
- [Guide Dell Latitude 7400](https://dl.dell.com/topicspdf/latitude-14-7400-laptop_owners-manual2_en-us.pdf)
