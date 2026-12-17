package dev.ensemble.ensemble_client.device

class DeviceToolException(
    val code: String,
    override val message: String,
) : Exception(message)

object DeviceErrorCodes {
    const val DENIED_BY_USER = "denied_by_user"
    const val CAPABILITY_DISABLED = "capability_disabled"
    const val NOT_SUPPORTED = "not_supported"
    const val INVALID_ARGS = "invalid_args"
    const val TIMEOUT = "timeout"
    const val CANCELLED = "cancelled"
    const val EXECUTION_FAILED = "execution_failed"
}
