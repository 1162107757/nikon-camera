package cc.huevia.shared;

import cc.huevia.account.AccountException;
import cc.huevia.account.AccountRepository;
import cc.huevia.library.SharedJson;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.Set;

/** Authenticates only the known activation operations without returning the bearer credential. */
final class SharedActivation {
    private static final Set<String> operations = Set.of(
            "activation.policy", "activation.status", "activation.trial", "activation.preview", "activation.redeem");

    private final AccountRepository accounts;
    private final AccountRepository.Transport transport;

    SharedActivation(AccountRepository accounts, AccountRepository.Transport transport) {
        this.accounts = accounts;
        this.transport = transport;
    }

    static boolean supports(String operation) { return operation != null && operations.contains(operation); }

    Map<String, Object> request(String operation, Map<String, Object> arguments) throws IOException {
        if (!supports(operation)) throw new IOException("未知的授权操作。");
        if ("activation.policy".equals(operation)) {
            return response(transport.request("GET", "/activation/policy", null, null));
        }
        String installation = SharedRuntime.text(arguments, "installationId", 128);
        String owner = SharedRuntime.text(arguments, "owner", 64);
        if (!installation.matches("[A-Za-z0-9_-]{22,128}") || owner.isEmpty()) {
            throw new IOException("授权凭证信息无效，请重新登录。");
        }
        Map<String, Object> body = SharedRuntime.map("installationId", installation);
        if ("activation.preview".equals(operation) || "activation.redeem".equals(operation)) {
            body.put("code", SharedRuntime.text(arguments, "code", 128));
        }
        if ("activation.redeem".equals(operation)) body.put("expectedAccountId", owner);
        return response(accounts.requestWithSession(this::authenticatedRequest, "POST", "/" + operation.replace('.', '/'),
                SharedJson.encode(body).getBytes(StandardCharsets.UTF_8), true, owner));
    }

    private AccountRepository.Response authenticatedRequest(String method, String path, String bearer, byte[] body)
            throws IOException {
        AccountRepository.Response result = transport.request(method, path, bearer, body);
        if (result.status == 401) {
            // The activation service and the account service can be reached through different origins.
            // Preserve a valid account session until its original authority rejects it.
            int accountStatus = transport.request("GET", "/auth/me", bearer, null).status;
            if (accountStatus == 200) {
                throw new AccountException("ACTIVATION_SESSION_UNRECOGNIZED", 409,
                        "授权服务暂未识别当前登录，请联系管理员。");
            }
            if (accountStatus != 401) throw invalid();
        }
        return result;
    }

    private static Map<String, Object> response(AccountRepository.Response response) throws IOException {
        if (response.body.length > AccountRepository.MAX_RESPONSE_BYTES) throw invalid();
        if (response.status >= 200 && response.status < 300) {
            return SharedJson.object(new String(response.body, StandardCharsets.UTF_8));
        }
        if (response.status == 401) {
            throw new AccountException("USER_LOGIN_REQUIRED", 401, "登录已失效，请重新登录。");
        }
        if (response.status == 429) {
            throw new AccountException("ACTIVATION_RATE_LIMITED", 429, "操作过于频繁，请稍后再试。");
        }
        if (response.status < 500 && response.body.length > 0) {
            Map<String, Object> body = SharedJson.object(new String(response.body, StandardCharsets.UTF_8));
            if (body.get("error") instanceof Map) {
                Map<String, Object> error = SharedRuntime.object(body.get("error"));
                String code = SharedRuntime.text(error, "code", 64);
                String message = SharedRuntime.text(error, "message", 160);
                if (code.matches("[A-Z_]{1,64}") && !message.trim().isEmpty()) {
                    throw new AccountException(code, response.status, message);
                }
            }
        }
        throw invalid();
    }

    private static IOException invalid() {
        return new IOException("激活服务暂不可用，请联网后重试。");
    }
}
