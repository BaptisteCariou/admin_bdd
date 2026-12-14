# Déploiement automatisé avec Ansible (Section 4)

Ce dossier contient un playbook Ansible simple permettant de provisionner une machine Linux (VM Ubuntu/Debian) et d'y déployer automatiquement le cluster TiDB HA + MinIO + Prometheus/Grafana ainsi qu'une tâche `cron` de sauvegarde quotidienne vers MinIO S3.

## Prérequis

- Ansible installé sur la machine de contrôle (ou sous WSL) : `pip install ansible`
- Accès SSH par clé vers la VM cible renseignée dans `inventory.ini`

## Vérification syntaxique (sans exécution)

```bash
ansible-playbook -i infra/ansible/inventory.ini infra/ansible/playbook.yml --syntax-check
```

## Simulation (dry-run) et déploiement

```bash
# Test de connectivité SSH
ansible -i infra/ansible/inventory.ini tidb_hosts -m ping

# Déploiement complet
ansible-playbook -i infra/ansible/inventory.ini infra/ansible/playbook.yml
```
