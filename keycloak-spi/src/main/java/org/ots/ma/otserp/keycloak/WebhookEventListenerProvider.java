package org.ots.ma.otserp.keycloak;

import java.io.IOException;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.Base64;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import org.jboss.logging.Logger;
import org.keycloak.events.Event;
import org.keycloak.events.EventListenerProvider;
import org.keycloak.events.admin.AdminEvent;
import org.keycloak.events.admin.OperationType;
import org.keycloak.events.admin.ResourceType;
/**
 * Posts signed JSON to the ERP backend when an admin deletes a user in Keycloak.
 * Failures are logged but do not block the admin operation.
 */
public class WebhookEventListenerProvider implements EventListenerProvider {

    private static final Logger LOG = Logger.getLogger(WebhookEventListenerProvider.class);

    private final String webhookUrl;
    private final String secret;
    private final String signatureHeader;

    public WebhookEventListenerProvider(String webhookUrl, String secret, String signatureHeader) {
        this.webhookUrl = webhookUrl;
        this.secret = secret;
        this.signatureHeader = signatureHeader;
    }

    @Override
    public void onEvent(Event event) {
        // User-login events not used for this integration.
    }

    @Override
    public void onEvent(AdminEvent event, boolean includeRepresentation) {
        if (event.getResourceType() != ResourceType.USER) {
            return;
        }
        if (event.getOperationType() != OperationType.DELETE) {
            return;
        }
        if (webhookUrl == null || webhookUrl.isBlank() || secret == null || secret.isBlank()) {
            LOG.warnf("OTS webhook listener misconfigured (url or secret empty); skipping notify");
            return;
        }

        String resourcePath = event.getResourcePath();
        String resourceId = extractUserId(resourcePath);
        String payload = buildJsonPayload(resourcePath, resourceId);
        sendWebhook(payload);
    }

    private static String extractUserId(String resourcePath) {
        if (resourcePath == null || !resourcePath.contains("/")) {
            return null;
        }
        return resourcePath.substring(resourcePath.lastIndexOf('/') + 1);
    }

    private static String buildJsonPayload(String resourcePath, String resourceId) {
        long ts = System.currentTimeMillis();
        return "{"
                + "\"resourceType\":\"USER\","
                + "\"operationType\":\"DELETE\","
                + "\"resourcePath\":"
                + jsonString(resourcePath)
                + ","
                + "\"resourceId\":"
                + jsonString(resourceId)
                + ","
                + "\"timestamp\":"
                + ts
                + "}";
    }

    private static String jsonString(String value) {
        if (value == null) {
            return "null";
        }
        String escaped =
                value.replace("\\", "\\\\").replace("\"", "\\\"").replace("\r", "").replace("\n", "\\n");
        return "\"" + escaped + "\"";
    }

    private void sendWebhook(String payload) {
        HttpURLConnection conn = null;
        try {
            URL url = new URL(webhookUrl);
            conn = (HttpURLConnection) url.openConnection();
            conn.setRequestMethod("POST");
            conn.setRequestProperty("Content-Type", "application/json; charset=UTF-8");
            conn.setRequestProperty(signatureHeader, sign(payload));
            conn.setConnectTimeout(5000);
            conn.setReadTimeout(10000);
            conn.setDoOutput(true);
            conn.getOutputStream().write(payload.getBytes(StandardCharsets.UTF_8));
            int code = conn.getResponseCode();
            if (code >= 200 && code < 300) {
                drain(conn.getInputStream());
            } else {
                LOG.warnf("OTS webhook POST returned HTTP %s for url %s", code, webhookUrl);
                drain(conn.getErrorStream());
            }
        } catch (Exception e) {
            LOG.warnf(e, "OTS webhook POST failed for url %s", webhookUrl);
        } finally {
            if (conn != null) {
                conn.disconnect();
            }
        }
    }

    private static void drain(InputStream stream) throws IOException {
        if (stream == null) {
            return;
        }
        try (InputStream in = stream) {
            in.readAllBytes();
        }
    }

    private String sign(String payload) throws Exception {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(secret.getBytes(StandardCharsets.UTF_8), "HmacSHA256"));
        return Base64.getEncoder().encodeToString(mac.doFinal(payload.getBytes(StandardCharsets.UTF_8)));
    }

    @Override
    public void close() {
        // no-op
    }
}
