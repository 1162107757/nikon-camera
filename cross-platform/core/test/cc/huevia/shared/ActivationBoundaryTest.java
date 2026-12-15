package cc.huevia.shared;

import cc.huevia.account.AccountException;
import cc.huevia.account.AccountRepository;
import cc.huevia.library.SharedJson;
import java.nio.charset.StandardCharsets;
import java.util.Map;

final class ActivationBoundaryTest {
    private static final String OWNER = "99ac13bb-d252-4dd9-beb3-e65d1f735122";
    private static final String INSTALLATION = "native-installation-A-98765abc123456789";
    private static final String BEARER = "a".repeat(43);
    private static final String TIME = "2026-01-01T00:00:00Z";

    private static final class Store implements AccountRepository.Store {
        private byte[] value;
        public byte[] read() { return value; }
        public void write(byte[] incoming) { value = incoming.clone(); }
        public void clear() { value = null; }
    }

    private static final class Transport implements AccountRepository.Transport {
        int accountStatus = 200;
        int activationStatus = 200;
        Map<String, Object> lastBody;
        String lastPath;

        public AccountRepository.Response request(String method, String path, String bearer, byte[] body)
                throws java.io.IOException {
            lastPath = path;
            if (path.equals("/activation/policy")) {
                require("GET".equals(method) && bearer == null && body == null);
                return response(200, SharedRuntime.map("policy", "signed"));
            }
            if (path.equals("/auth/login")) {
                Map<String, Object> user = SharedRuntime.map("id", OWNER, "username", "test_user", "nickname", "",
                        "avatarUrl", "", "provider", "password", "status", "active", "createdAt", TIME,
                        "lastLoginAt", TIME, "updatedAt", TIME, "loginCount", 1);
                return response(200, SharedRuntime.map("tokenType", "Bearer", "accessToken", BEARER, "user", user,
                        "expiresAt", "2099-01-01T00:00:00Z"));
            }
            require(BEARER.equals(bearer));
            if ("/auth/me".equals(path)) return response(accountStatus, Map.of());
            require("POST".equals(method));
            lastBody = SharedJson.object(new String(body, StandardCharsets.UTF_8));
            return response(activationStatus, SharedRuntime.map("policy", "signed", "accountId", OWNER));
        }
    }

    static int run() throws Exception {
        Store store = new Store();
        Transport transport = new Transport();
        AccountRepository accounts = new AccountRepository(store, transport);
        SharedActivation activation = new SharedActivation(accounts, transport);
        require("signed".equals(activation.request("activation.policy", Map.of()).get("policy")));
        accounts.login("test_user", "local-test-password");
        Map<String, Object> payload = SharedRuntime.map("installationId", INSTALLATION, "owner", OWNER, "code", "card");
        require(OWNER.equals(activation.request("activation.preview", payload).get("accountId")));
        require(transport.lastBody.equals(Map.of("installationId", INSTALLATION, "code", "card")));
        activation.request("activation.redeem", payload);
        require(transport.lastBody.equals(Map.of("installationId", INSTALLATION, "code", "card", "expectedAccountId", OWNER)));

        transport.activationStatus = 401;
        try {
            activation.request("activation.status", payload);
            throw new AssertionError("Cross-origin authorization mismatch was accepted");
        } catch (AccountException expected) {
            require("ACTIVATION_SESSION_UNRECOGNIZED".equals(expected.code));
        }
        require("/auth/me".equals(transport.lastPath));
        require(accounts.cachedSession() != null && store.value != null);

        transport.accountStatus = 401;
        try {
            activation.request("activation.status", payload);
            throw new AssertionError("Expired login was accepted");
        } catch (AccountException expected) {
            require(expected.status == 401);
        }
        require(accounts.cachedSession() == null && store.value == null);
        System.out.println("PASS 9 activation bridge checks; guest request, account binding and safe session rejection");
        return 9;
    }

    private static AccountRepository.Response response(int status, Map<String, Object> body) {
        return new AccountRepository.Response(status, SharedJson.encode(body).getBytes(StandardCharsets.UTF_8));
    }

    private static void require(boolean valid) {
        if (!valid) throw new AssertionError("Activation request violated its account or transport boundary");
    }
}
