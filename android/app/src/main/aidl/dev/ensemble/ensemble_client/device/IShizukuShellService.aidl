package dev.ensemble.ensemble_client.device;

interface IShizukuShellService {
    void destroy() = 16777114;
    int getUid() = 1;
    String exec(String requestId, String command, String cwd, String envJson, int timeoutMs) = 2;
    boolean cancel(String requestId) = 3;
}
