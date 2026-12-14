# TP1 — Redondance d'un service sur plusieurs serveurs (OréadeTrack)

Module **Architecture de systèmes répartis** · BTC2 · Jour 1/5

Objectif : rendre le service web OréadeTrack tolérant à la panne d'un serveur. On l'a dupliqué sur deux nœuds (`n1`, `n2`) derrière une **adresse IP virtuelle flottante** (VIP `192.168.56.100`) gérée par **keepalived / VRRP**. On a ensuite mesuré le temps de reprise (RTO) et documenté les limites de cette solution.

## Architecture

| VM | Rôle | IP (host-only `enp0s8`) |
|---|---|---|
| `adm` | client / sonde / répartiteur (bonus) | 192.168.56.10 |
| `n1` | nginx + keepalived **MASTER** (prio 150) | 192.168.56.11 |
| `n2` | nginx + keepalived **BACKUP** (prio 100) | 192.168.56.12 |
| VIP | `www.oreade.lab` | **192.168.56.100** |

Debian 12 sous VirtualBox (3 clones liés), carte 1 en NAT, carte 2 en réseau privé hôte.

## Résultats

| Critère de réussite | Résultat |
|---|---|
| `/health` → 200 `ok` sur n1 et n2 | ✅ |
| VIP présente sur un seul nœud | ✅ n1 |
| Arrêt de nginx sur le nœud actif → VIP déplacée en moins de 10 s | ✅ **≈ 6,3 s** (11 sondes en échec) |
| Extinction brutale du nœud actif → VIP déplacée en moins de 10 s | ✅ **≈ 3,6 s** (4 sondes en échec) |
| Limites mesurées, preuve à l'appui | ✅ 5 limites (voir `rendu/tp1-limites.md`) |
| `keepalived.conf` ne diffèrent que par `router_id`, `state`, `priority` | ✅ |
| Snapshot `fin-TP1` sur les 3 VM | ✅ |

## Contenu du dépôt

```
configs/   keepalived-n1.conf, keepalived-n2.conf, nginx-oreade, nginx-oreade-lb
scripts/   chk_oreade.sh (sonde locale), watch-vip.sh (mesure RTO), tp1-script-installation.sh
rendu/     tp1-mission1.txt, tp1-vip.txt, tp1-rto.md, tp1-limites.md
```

| Livrable demandé | Fichier |
|---|---|
| 1. Sorties curl + réponse sur l'adresse de publication | [`rendu/tp1-mission1.txt`](rendu/tp1-mission1.txt) |
| 2. Configurations keepalived | [`configs/keepalived-n1.conf`](configs/keepalived-n1.conf), [`configs/keepalived-n2.conf`](configs/keepalived-n2.conf) |
| 3. `ip -4 addr` des deux nœuds + curl sur la VIP | [`rendu/tp1-vip.txt`](rendu/tp1-vip.txt) |
| 4. Mesures d'indisponibilité et explications | [`rendu/tp1-rto.md`](rendu/tp1-rto.md) |
| 5. Tableau des limites + bonus | [`rendu/tp1-limites.md`](rendu/tp1-limites.md) |
| 6. Snapshot VirtualBox `fin-TP1` | pris sur les 3 VM |

## Ce qu'il faut retenir

- Deux serveurs identiques ne protègent pas le client tant qu'il vise l'adresse d'**un** serveur. C'est l'**adresse de publication flottante** qui apporte la redondance.
- `weight -60` fait passer n1 de 150 à **90 < 100** quand nginx meurt, donc n2 prend la VIP. Avec `-20`, on aurait 130 > 100 : n1 garderait la VIP avec un service mort.
- Une panne franche (machine éteinte) est détectée plus vite, via 3 × `advert_int`, qu'une panne de service, qui doit attendre `interval` × `fall` de la sonde locale.
- keepalived ne réplique pas les données, n'ordonne pas le démarrage des services, n'a pas de quorum (split-brain démontré) et préempte inutilement. C'est le cahier des charges du **TP2 (Pacemaker/Corosync)**.

*TP réalisé avec l'aide de Claude (Anthropic).*
