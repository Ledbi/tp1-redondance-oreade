# TP1 — Mission 3.3 : ce que cette redondance ne sait pas faire

Ce tableau sert de cahier des charges pour le TP2 (Pacemaker/Corosync).

| Limite constatée | Preuve obtenue (commande / observation) | Exigence pour le TP2 |
|---|---|---|
| **L'état applicatif n'est pas répliqué** | Sur n2, alors nœud actif : `echo "export-flotte-2026-10.csv" > /var/www/oreade/uploads/export-flotte-2026-10.csv`. Depuis adm, `curl -s http://192.168.56.100/uploads/` liste le fichier (26 octets, servi par n2). Après la bascule vers n1, le même `curl` renvoie une liste **vide** et `X-Served-By: n1`. Le fichier n'existe que sur le disque de n2. | Stockage **partagé ou répliqué** (DRBD, NFS, GlusterFS…) géré comme une **ressource du cluster**, montée sur le seul nœud actif. RPO = 0 pour les dépôts clients. |
| **Rien ne garantit l'ordre « VIP après service »** | Au démarrage, keepalived peut prendre la VIP avant que nginx réponde : seule la sonde (toutes les 2 s, `rise 2`) corrige après coup. Inversement, en 3.1, n1 a gardé la VIP **plusieurs secondes** avec nginx arrêté (journal : `chk_oreade now returning 7` à 12:10:05, VIP rendue à 12:10:10), d'où 11 requêtes en échec. keepalived ne gère pas le service : il ne fait que l'observer. | Le cluster **pilote** les ressources (start/stop/monitor) avec des **contraintes d'ordre et de colocalisation** : « démarrer nginx, puis la VIP, sur le même nœud ». Arrêt dans l'ordre inverse. |
| **Aucune notion de quorum : un lien coupé donne deux maîtres** | Sur n2, blocage des annonces VRRP entrantes (`nft … ip protocol vrrp drop`, n1 restant en vie). Journal de n2 : `12:31:25 (VI_OREADE) Entering MASTER STATE` et `ip -4 -br addr show enp0s8` → `192.168.56.12/24 192.168.56.100/24`, pendant que n1 garde aussi la VIP. **Deux maîtres, même adresse : split-brain.** (À noter : débrancher le câble ne suffit pas, n2 passe en `FAULT STATE` car il voit son lien tomber.) | **Quorum** (majorité des votes : il faut au moins 3 votants, par exemple 2 nœuds + un arbitre/qdevice) et **fencing/STONITH** pour isoler le nœud douteux avant de reprendre ses ressources. |
| **La préemption fait basculer le service inutilement** | Fichier sur n2, puis redémarrage de n1. La sonde montre `12:25:14.394 200 n2` → `12:25:14.909 200 n1`. La VIP revient sur n1 alors que n2 était sain, et le fichier « disparaît » pour le client. | **Stickiness** des ressources (`resource-stickiness`) : une ressource reste là où elle tourne tant que ce nœud est sain. Retour manuel ou planifié. Avec keepalived : `nopreempt` / `preempt_delay`. |
| **Aucun compteur d'échec, aucune politique de retentative** | En 3.1, après l'échec de `chk_oreade`, keepalived s'est contenté de baisser la priorité : nginx **n'a jamais été relancé** sur n1 (il a fallu `systemctl start nginx` à la main). Aucun historique des échecs, aucun seuil, aucune alerte. | **Compteur d'échecs par ressource** (`failcount`), politique **redémarrer localement N fois puis migrer** (`migration-threshold`), `failure-timeout` pour oublier les vieux échecs, et alertes. |

## Mission bonus : répartition de charge ou bascule ?

Un répartiteur nginx sur adm:8080, avec n1 et n2 en `upstream`, alterne entre les deux nœuds :

```
$ for i in $(seq 1 6); do curl -s http://127.0.0.1:8080/ | grep -o 'Servi par.*'; done
Servi par : <strong>n1</strong></p>
Servi par : <strong>n1</strong></p>
Servi par : <strong>n2</strong></p>
Servi par : <strong>n1</strong></p>
Servi par : <strong>n2</strong></p>
Servi par : <strong>n1</strong></p>
```

**Ce que la répartition apporte et que la bascule n'apporte pas :** les **deux nœuds travaillent en même temps** (actif/actif). On double la capacité au lieu de garder un serveur en veille. En cas de panne d'un backend, `max_fails`/`proxy_next_upstream` retirent le nœud et rejouent la requête sur l'autre, souvent sans aucune erreur visible pour le client.

**Le nouveau point unique de défaillance : le répartiteur lui-même (adm).** Si adm tombe, plus rien ne répond. En prime, la répartition aggrave le problème d'état : un fichier déposé sur n1 est invisible quand la requête suivante arrive sur n2. Il faut donc un service **sans état** ou un **stockage partagé**. La solution classique combine les deux : **deux répartiteurs redondés par keepalived/VIP**, devant des backends sans état.

## Explications des directives (pour l'oral)

- `vrrp_script` / `track_script` : sonde de santé locale. Son échec modifie la priorité du nœud (`weight`).
- `interval 2` : la sonde passe toutes les 2 s. `timeout 3` : au-delà de 3 s, elle est considérée en échec.
- `fall 2` / `rise 2` : il faut 2 échecs de suite pour déclarer le service KO, et 2 succès pour le déclarer OK. Ça évite de basculer sur un simple raté.
- `weight -60` : pénalité de priorité quand la sonde échoue (150 → 90, sous les 100 du backup).
- `state MASTER/BACKUP` : état initial seulement. C'est la **priorité** qui décide ensuite.
- `virtual_router_id 51` : identifiant du groupe VRRP. Il doit être identique sur les deux nœuds, sinon ils ne se reconnaissent pas.
- `advert_int 1` : le maître annonce sa présence chaque seconde. Le backup se déclare maître après 3 annonces manquées.
- `authentication { auth_type PASS … }` : mot de passe partagé, en clair dans les paquets. Ça sert surtout à éviter les collisions entre groupes, pas à sécuriser.
- `virtual_ipaddress` : la VIP portée par le maître, annoncée par ARP gratuit lors de chaque prise.
- `enable_script_security` / `script_user root` : keepalived refuse d'exécuter un script modifiable par un utilisateur non privilégié. D'où le `chown root:root` + `chmod 755` sur `chk_oreade.sh`.

## Remarques sur l'environnement

- Les VM n'existaient pas encore. Elles ont été créées par **clonage lié** de la VM Debian 12 `tp-bash` (1 Go de RAM, carte 1 en NAT, carte 2 en réseau privé hôte `enp0s8`). Adresses : adm = .10, n1 = .11, n2 = .12.
- Le README du module (§2.6) n'étant pas fourni, `watch-vip.sh` a été réécrit à l'identique de son usage dans l'énoncé (une sonde toutes les 0,5 s, code `000` en cas d'échec).
- Les consoles étaient en QWERTY : elles ont été passées en AZERTY (`/etc/default/keyboard` + `setupcon`). Faute de pouvoir taper `|` dans la console, les commandes `curl … | grep …` ont été tapées sous la forme équivalente `grep … <(curl …)`, qui donne la même sortie.
- Une première mesure 3.1 (12:09) a été écartée : adm n'arrivait pas à joindre la VIP avant même la panne (cache ARP de adm pas encore à jour juste après la configuration). La mesure a été refaite proprement à 12:16, c'est celle du tableau.
