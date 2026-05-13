# Moodle AWS Maintenance Automation Demo

Sanitized portfolio demo of operational scripts used for Moodle maintenance on AWS-style Linux infrastructure. The repository shows backup automation, health checks, cron monitoring, restore workflows, disk alerts, cleanup jobs, and related systemd/cron configuration.

## Portfolio Safety

This repo is sanitized for public review:

- Real emails, IP addresses, bucket names, passwords, and credentials were replaced with demo placeholders.
- Secrets should live in `/etc/moodle-notify.env`, AWS credential files, or a managed secret store.
- Generated backups, SQL dumps, logs, certs, private keys, and compressed exports are ignored by git.
- Vendor/test fixtures from the original export were excluded to keep the repo focused on maintenance automation.

## Repository Layout

- `scripts/home_ubuntu/`: Moodle backup, restore, monitoring, health check, SSL/domain, and cleanup scripts.
- `cron/`: Example crontab and `/etc/cron.*` job definitions.
- `systemd/`: Relevant systemd service/timer examples for health and scheduled jobs.
- `metadata/`: File inventory from the sanitized export.
- `.env.example`: Example runtime configuration names.

## Main Workflows

- Database backup to S3-compatible storage
- Moodle code and moodledata backup
- Restore latest database, code, and moodledata archives from S3
- Disk usage alerting
- Moodle cron safety wrapper and cron monitoring
- Post-boot and auto-reboot health checks
- MySQL check and tuning reports
- Old backup cleanup and snapshot copy workflows

## Configuration

Create `/etc/moodle-notify.env` on the server:

```bash
EMAIL_SENDER=moodle-alerts@example.com
EMAIL_PASSWORD=replace-with-app-password
EMAIL_RECEIVERS=ops-team@example.com
SMTP_SERVER=smtp.example.com
SMTP_PORT=587
AWS_REGION=ca-central-1
S3_BUCKET=demo-moodle-backup
MOODLE_URL=https://example.com/moodle
```

AWS credentials should be configured outside the repo, for example:

```bash
export AWS_SHARED_CREDENTIALS_FILE=/home/ubuntu/.aws/credentials
```

## Notes

These scripts are a demo of practical operations automation, not a drop-in production package. Before using similar scripts in production, review paths, permissions, retention policy, backup encryption, restore drills, credential handling, and monitoring integration.
