#include <curl/curl.h>
#include <stdio.h>
#include <unistd.h>
#include <stdlib.h>

// Supply one end of a connected local socket pair. No network listener or
// network connection is used. Keep normal hostname and chain verification.
static int fd;
static curl_socket_t take_socket(void *unused, curlsocktype type, struct curl_sockaddr *addr) {
    int result = fd;
    fd = CURL_SOCKET_BAD;
    return result;
}
static int connected(void *unused, curl_socket_t sock, curlsocktype purpose) {
    return CURL_SOCKOPT_ALREADY_CONNECTED;
}
static CURLcode simulate(CURL *session) {
    char errors[CURL_ERROR_SIZE] = {0};
    if (curl_easy_setopt(session,CURLOPT_OPENSOCKETFUNCTION,take_socket) ||
        curl_easy_setopt(session,CURLOPT_SOCKOPTFUNCTION,connected) ||
        curl_easy_setopt(session,CURLOPT_CAINFO, "ca.pem") ||
        curl_easy_setopt(session,CURLOPT_TIMEOUT, 6L) ||
        curl_easy_setopt(session,CURLOPT_ERRORBUFFER,errors)) return CURLE_FAILED_INIT;
    CURLcode code = curl_easy_perform(session);
    if(code) fprintf(stderr, "%s\n", errors);
    curl_easy_setopt(session,CURLOPT_ERRORBUFFER,NULL);
    return code;
}
#define curl_easy_perform(handle) simulate(handle)
#include "MailSMTP.h"
int main(int argc, char **argv) {
    if (argc != 3) return 2;
    fd = atoi(argv[1]);
    unsigned char data[65536];
    size_t size=fread(data,1,sizeof data,stdin);
    if (size==0 || size==sizeof data) return 2;
    int success = mailSubmit(argv[2], "test", "synthetic", "team@example.test", "lea@example.test", data, size);
    fprintf(stderr, "result=%d\n", success);
    return success == MailAccepted ? 0 : 1;
}
