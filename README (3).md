# Propre.sn – MVP
Prérequis : Node 20.6+.
    cp .env.example .env   # puis éditez JWT_SECRET, ADMIN_PHONE, ADMIN_PASSWORD
    npm install && npm start   # http://localhost:3000
En développement, le code SMS s'affiche dans la console et les paiements se confirment via un lien de simulation.
En production (NODE_ENV=production) : brancher un fournisseur SMS (sendSms dans server.js), configurer Wave (WAVE_API_KEY, WAVE_WEBHOOK_SECRET, webhook vers /api/webhooks/wave), mettre HTTPS devant (Caddy/Nginx), sauvegarder data.db.
