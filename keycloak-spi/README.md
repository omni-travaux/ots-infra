# Keycloak event listener — OTS ERP user delete webhook

This module is a **Keycloak Server SPI** (`EventListenerProvider`) that notifies the OTS ERP backend when an **admin deletes a user** in Keycloak. The HTTP payload and **HMAC-SHA256** signing match `KeycloakWebhookController` in the Spring Boot app.

## Build

The module is included from `back-end/settings.gradle`, so use the backend wrapper (JDK 21):

```bash
cd back-end
./gradlew :keycloak-event-listener:jar
```

The JAR is written to:

`keycloak-event-listener/build/libs/ots-keycloak-webhook-listener.jar`

Docker Compose mounts that file into the **stock** Keycloak image at `/opt/keycloak/providers/` (no custom Keycloak Dockerfile). Build the JAR **before** `docker compose up` so the bind mount points at a real file.

## Keycloak configuration

1. **Realm**: enable **Admin events** (and details if you need the listener to receive rich events).
2. **Event listeners**: add `ots-webhook` alongside `jboss-logging` (realm → Realm settings → Events).

For **local Docker Compose**, `realm-export.json` includes `adminEventsEnabled` and `eventsListeners` so a dev import picks up the listener id.

For **production**, configure the same in the Keycloak Admin UI (or your own realm import process). **Do not** commit secrets into realm JSON.

## SPI options (Quarkus / container env)

Provider id: `ots-webhook`. Map options using Keycloak’s `spi-events-listener--<id>--<key>` form, for example:

| Property        | Example env / property |
|----------------|-------------------------|
| Webhook URL    | `KC_SPI_EVENTS_LISTENER_OTS_WEBHOOK_WEBHOOK_URL=http://ots-erp-backend:8080/api/v1/webhooks/keycloak/admin-events` |
| Shared secret  | `KC_SPI_EVENTS_LISTENER_OTS_WEBHOOK_SECRET=<same as KEYCLOAK_WEBHOOK_SECRET on backend>` |
| Signature header | `KC_SPI_EVENTS_LISTENER_OTS_WEBHOOK_SIGNATURE_HEADER=X-KC-Signature` (optional) |

The backend must define the same secret (`keycloak.webhook.secret` / `KEYCLOAK_WEBHOOK_SECRET`).

## Behaviour

- Only **USER** + **DELETE** admin events trigger the webhook.
- JSON body fields: `resourceType`, `operationType`, `resourcePath`, `resourceId`, `timestamp`.
- Network or HTTP errors are **logged** and **do not** roll back the Keycloak delete.
