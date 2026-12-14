# TP1 — Mission 3 : mesure du temps d'indisponibilité (RTO)

Mesures faites depuis **adm** avec `/home/oreade/watch-vip.sh` : une requête sur `http://192.168.56.100/health` toutes les 0,5 s. Chaque ligne donne l'heure, le code HTTP (`000` = pas de réponse) et le nœud qui a répondu (en-tête `X-Served-By`).

| Panne | Sondes en échec (`grep -c ' 000'`) | Dernière réponse OK | Première réponse après bascule | **Indisponibilité** |
|---|---|---|---|---|
| 3.1 Panne de service (`systemctl stop nginx` sur n1) | **11** | 12:16:50.291 (n1) | 12:16:57.107 (n2) | **≈ 6,3 s** |
| 3.2 Panne brutale (coupure de courant de n1) | **4** | 12:20:37.034 (n1) | 12:20:41.547 (n2) | **≈ 3,6 s** |

Les deux bascules restent sous les 10 s demandées dans les critères de réussite.

## 3.1 Panne de service : le processus meurt, le serveur vit

Relevé de la sonde (extrait) :

```
12:16:50.291 200 n1
12:16:50.811 000
...            (11 lignes 000)
12:16:56.587 000
12:16:57.107 200 n2
```

Journal keepalived de n1 lors de la même manipulation (premier essai, 12:10) :

```
12:10:05 n1 Keepalived_vrrp: Script `chk_oreade` now returning 7
12:10:07 n1 Keepalived_vrrp: VRRP_Script(chk_oreade) failed (exited with status 7)
12:10:07 n1 Keepalived_vrrp: (VI_OREADE) Changing effective priority from 150 to 90
12:10:10 n1 Keepalived_vrrp: (VI_OREADE) Master received advert from 192.168.56.12 with higher priority 100, ours 90
12:10:10 n1 Keepalived_vrrp: (VI_OREADE) Entering BACKUP STATE
```

**Quel élément a fait perdre la VIP à n1 ?** C'est le bloc `track_script { chk_oreade }`. Toutes les 2 s (`interval 2`), keepalived lance `/usr/local/bin/chk_oreade.sh`, qui fait un `curl` sur `http://127.0.0.1/health`. Avec nginx arrêté, `curl` renvoie 7 (connexion refusée). Après 2 échecs consécutifs (`fall 2`), le script est déclaré en échec et keepalived applique `weight -60` à la priorité de n1.

**Pourquoi 150 − 60 = 90 < 100 ?** La priorité effective de n1 tombe à 90. n2 annonce 100, donc devient le meilleur candidat : n1 voit une annonce de priorité supérieure, repasse BACKUP et retire la VIP. n2 la prend et l'annonce par ARP gratuit.

**Avec `weight -20` ?** n1 descendrait à 150 − 20 = 130, ce qui reste supérieur à 100. n1 resterait donc MASTER et garderait la VIP alors que nginx est mort : les clients recevraient des erreurs indéfiniment. La règle à retenir : il faut que `prio_maître − |weight| < prio_backup`, soit ici |weight| > 50.

Décomposition du délai d'environ 6 s : jusqu'à 2 s avant le premier passage du script, puis 2 s pour le 2ᵉ échec (`fall 2`), puis environ 1 à 3 s pour que n2 reçoive l'annonce à 90, passe MASTER et que l'ARP gratuit soit pris en compte.

## 3.2 Panne brutale du serveur

Relevé de la sonde :

```
12:20:37.034 200 n1
12:20:37.969 000
12:20:39.022 000
12:20:39.972 000
12:20:40.987 000
12:20:41.547 200 n2
```

*(Coupure faite avec VirtualBox → Fermer → « Éteindre la machine », l'équivalent graphique de `VBoxManage controlvm "oreade-n1" poweroff`.)*

**Pourquoi c'est plus rapide qu'en 3.1 ?** Le mécanisme de détection n'est pas le même :
- En **3.1**, n1 continue d'envoyer ses annonces VRRP. C'est sa **sonde locale** qui doit d'abord échouer deux fois (`interval 2` × `fall 2`, soit environ 4 s) avant que sa priorité baisse.
- En **3.2**, n1 disparaît d'un coup. n2 ne reçoit plus d'annonces et, au bout du *master down interval* = 3 × `advert_int` (+ un temps de *skew* = (256 − 100)/256 ≈ 0,6 s), soit environ **3,6 s**, il se déclare MASTER. C'est exactement ce qu'on mesure.

On aboutit au paradoxe suivant : une panne « douce » (service seul) coûte plus cher qu'une panne franche, parce qu'il faut d'abord la diagnostiquer.

## Retour de n1 : préemption

Au redémarrage de n1 (`VBoxManage startvm "oreade-n1" --type headless`, fait ici depuis l'interface VirtualBox), keepalived et nginx démarrent avec la machine. n1 annonce sa priorité 150, plus haute que les 100 de n2, et **reprend la VIP** :

```
12:25:14.394 200 n2
12:25:14.909 200 n1
```

C'est un **second basculement inutile**, puisque n2 fonctionnait parfaitement. Ici, il est passé inaperçu pour la sonde (0 échec), mais chaque bascule coupe les connexions TCP en cours et peut faire perdre des données (voir la 3.3).

**Nom du problème : la préemption VRRP.** Le nœud de plus haute priorité reprend toujours la main dès son retour. Ça peut même créer du *flapping* si un nœud instable redémarre en boucle.

**Contre-mesure : `nopreempt`** dans `vrrp_instance`. Cette option exige `state BACKUP` sur les deux nœuds, la priorité servant seulement à départager au démarrage. Un nœud revenu attend alors que le maître actuel tombe pour reprendre la VIP. Une variante est `preempt_delay 300`, qui ne reprend la main qu'après 5 min de stabilité.
