# Polices embarquées

L'application embarque deux polices, dans `WaveFlow/Resources/Fonts/`, pour
la direction artistique Sonic Editorial. Toutes deux sont sous **SIL Open
Font License 1.1**, dont le texte est rangé à côté d'elles, dans
`WaveFlow/Resources/Fonts/`. Elles sont livrées telles
quelles — seul le nom du fichier change — et ce sont les mêmes fichiers,
octet pour octet, que ceux de WaveFlow Android (`app/src/main/res/font/`).

| Fichier dans `Resources/Fonts/` | Fichier d'origine                  | Licence                   |
|---------------------------------|------------------------------------|---------------------------|
| `DMSans.ttf`                    | `DMSans[opsz,wght].ttf`            | `OFL-DMSans.txt`          |
| `PlayfairDisplay-Italic.ttf`    | `PlayfairDisplay-Italic[wght].ttf` | `OFL-PlayfairDisplay.txt` |

Source : le dépôt [`google/fonts`](https://github.com/google/fonts), dossiers
`ofl/dmsans` (commit `5b35b72`) et `ofl/playfairdisplay` (commit `f4f3b47`),
récupérés le 24/11/2026 pour Android.

```text
8cd08d97e89c24d0aa92edd2f0f4c8ee6195eee9b7c9f154865a58b02f0c1c0d  DMSans.ttf
a5e26dc5e2e77fb2803a0bf02fd4f81ee136ec8dea863ccdb0c59a263b21378b  PlayfairDisplay-Italic.ttf
```

La condition 2 de l'OFL veut que chaque copie distribuée de la police porte
son copyright **et le texte de la licence**. Les métadonnées des fichiers
(table `name`) n'ont que le copyright, une mention et une adresse
(`scripts.sil.org/OFL`) : ça ne suffit pas. Les deux textes vivent donc dans
`WaveFlow/Resources/Fonts/`, que le groupe synchronisé d'Xcode copie à la
racine du bundle, à côté des polices — `SonicTypographyTests` vérifie qu'ils
y sont. Ce dossier-ci, hors de `WaveFlow/`, ne garde que cette notice, qui
n'a rien à faire dans l'app.

« Playfair Display » est un nom réservé par sa licence : une version modifiée
de la police ne pourrait pas le garder. Pour la sous-ensembler ou la retoucher
un jour, il faudrait la renommer.
