# Security

Use the repository's **Security → Report a vulnerability** form to send a private report once private vulnerability reporting is enabled. If the form is unavailable, contact the maintainer through a private channel you already use and ask for a route for the report. Keep security details out of public issues.

Include the affected version, platform, observed impact and enough context to identify the problem. Use sample data. Omit Koofr passwords, authorization headers, signing keys, private files and real download paths.

Solune Bridge connects directly to Koofr over HTTPS/WebDAV and stores app credentials through platform secure storage. Solune Bridge does not add end-to-end encryption. Local drafts, cached metadata and downloads can persist after disconnecting. To invalidate a device's app password, revoke it in Koofr. For issues with Koofr itself, use [Koofr Help](https://koofr.eu/help/).
