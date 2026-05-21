package org.ots.ma.otserp.keycloak;

import org.keycloak.Config;
import org.keycloak.events.EventListenerProvider;
import org.keycloak.events.EventListenerProviderFactory;
import org.keycloak.models.KeycloakSession;
import org.keycloak.models.KeycloakSessionFactory;

public class WebhookEventListenerProviderFactory implements EventListenerProviderFactory {

    /** Must match {@code eventsListeners} entry in realm JSON / admin UI. */
    public static final String ID = "ots-webhook";

    private String webhookUrl;
    private String secret;
    private String signatureHeader;

    @Override
    public EventListenerProvider create(KeycloakSession session) {
        return new WebhookEventListenerProvider(webhookUrl, secret, signatureHeader);
    }

    @Override
    public void init(Config.Scope config) {
        webhookUrl = firstNonBlank(config.get("webhook-url"), config.get("webhookUrl"));
        secret = firstNonBlank(config.get("secret"), config.get("webhookSecret"));
        signatureHeader = firstNonBlank(config.get("signature-header"), config.get("signatureHeader"));
        if (signatureHeader == null || signatureHeader.isBlank()) {
            signatureHeader = "X-KC-Signature";
        }
    }

    private static String firstNonBlank(String a, String b) {
        if (a != null && !a.isBlank()) {
            return a;
        }
        if (b != null && !b.isBlank()) {
            return b;
        }
        return null;
    }

    @Override
    public void postInit(KeycloakSessionFactory factory) {
        // no-op
    }

    @Override
    public void close() {
        // no-op
    }

    @Override
    public String getId() {
        return ID;
    }
}
