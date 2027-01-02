#ifndef IMCP_MAIL_SMTP_H
#define IMCP_MAIL_SMTP_H
#include <curl/curl.h>
#include <string.h>

// Swift cannot call curl_easy_setopt's variadic ABI directly.
// Keep the password and MIME bytes off disk and out of process arguments.
struct MailBytes {
    const unsigned char *data;
    size_t count;
    int authenticated;
    int started;
};

// libcurl can continue without authentication if the server advertises no SASL.
// Only a completed SMTP AUTH exchange may lead to a message transaction.
static inline size_t mailResponse(char *line, size_t size, size_t n, void *context) {
    struct MailBytes *input = (struct MailBytes *)context;
    size_t length = size * n;
    // RFC 5321 section 4.2 permits a final reply line without explanatory text.
    if ((length >= 4 && !memcmp(line, "235 ", 4)) ||
        (length == 5 && !memcmp(line, "235\r\n", 5))) {
        input->authenticated = 1;
    }
    return length;
}

static inline int mailReady(void *context, char *remote, char *local, int port, int localPort) {
    (void)remote; (void)local; (void)port; (void)localPort;
    return ((struct MailBytes *)context)->authenticated ? CURL_PREREQFUNC_OK : CURL_PREREQFUNC_ABORT;
}

enum MailSubmitResult {
    MailAccepted = 1, MailUncertain = 0, MailAuthenticationFailed = -1,
    MailConfigurationFailed = -2, MailRejected = -3, MailConnectionFailed = -4
};

static inline size_t mailRead(char *buffer, size_t size, size_t count, void *context) {
    struct MailBytes *input = (struct MailBytes *)context;
    if (!input->authenticated) return CURL_READFUNC_ABORT;
    input->started = 1;
    size_t length = size * count;
    if (length > input->count) length = input->count;
    if (length) memcpy(buffer, input->data, length);
    input->data += length;
    input->count -= length;
    return length;
}

static inline int mailSubmit(const char *url, const char *username, const char *password,
                             const char *from, const char *to,
                             const unsigned char *bytes, size_t length) {
    CURL *session = curl_easy_init();
    if (!session) return MailConfigurationFailed;
    struct MailBytes input = {bytes, length, 0, 0};
    struct curl_slist *recipients = curl_slist_append(NULL, to);
    int accepted = MailConfigurationFailed;
    long status = 0;
    if (!recipients) goto done;
#define MAIL_OPTION(key, value) if (curl_easy_setopt(session, key, value) != CURLE_OK) goto done
    MAIL_OPTION(CURLOPT_URL, url);
    MAIL_OPTION(CURLOPT_PROXY, "");
    MAIL_OPTION(CURLOPT_NOSIGNAL, 1L);
    MAIL_OPTION(CURLOPT_CONNECTTIMEOUT, 12L);
    MAIL_OPTION(CURLOPT_TIMEOUT, 45L);
    MAIL_OPTION(CURLOPT_USE_SSL, (long)CURLUSESSL_ALL);
    MAIL_OPTION(CURLOPT_SSLVERSION, (long)CURL_SSLVERSION_TLSv1_2);
    MAIL_OPTION(CURLOPT_SSL_VERIFYPEER, 1L);
    MAIL_OPTION(CURLOPT_SSL_VERIFYHOST, 2L);
    MAIL_OPTION(CURLOPT_USERNAME, username);
    MAIL_OPTION(CURLOPT_PASSWORD, password);
    MAIL_OPTION(CURLOPT_MAIL_FROM, from);
    MAIL_OPTION(CURLOPT_MAIL_RCPT, recipients);
    MAIL_OPTION(CURLOPT_HEADERFUNCTION, mailResponse);
    MAIL_OPTION(CURLOPT_HEADERDATA, &input);
    MAIL_OPTION(CURLOPT_PREREQFUNCTION, mailReady);
    MAIL_OPTION(CURLOPT_PREREQDATA, &input);
    MAIL_OPTION(CURLOPT_READFUNCTION, mailRead);
    MAIL_OPTION(CURLOPT_READDATA, &input);
    MAIL_OPTION(CURLOPT_UPLOAD, 1L);
#undef MAIL_OPTION
    CURLcode outcome = curl_easy_perform(session);
    curl_easy_getinfo(session, CURLINFO_RESPONSE_CODE, &status);
    if (outcome == CURLE_OK && input.started && !input.count && status >= 200 && status < 300)
        accepted = MailAccepted;
    else if (!input.started && (outcome == CURLE_LOGIN_DENIED || outcome == CURLE_ABORTED_BY_CALLBACK))
        accepted = MailAuthenticationFailed;
    else if (status >= 400 && status < 600)
        accepted = MailRejected;
    else
        accepted = input.started ? MailUncertain : MailConnectionFailed;
done:
    curl_easy_cleanup(session);
    curl_slist_free_all(recipients);
    return accepted;
}
#endif
