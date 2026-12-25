import Foundation

/// Two certificates and their verification code, made with OpenSSL so the code is checked against an
/// independent implementation. The private keys were discarded. To make a new set:
///
///     openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:secp384r1 -nodes -keyout /dev/null -out a.pem \
///       -days 3650 -subj "/CN=aaaaaaaa_aaaa_aaaa_aaaa_aaaaaaaaaaaa/O=KDE/OU=KDE Connect"
///     openssl req -x509 -newkey rsa:2048 -nodes -keyout /dev/null -out b.pem \
///       -days 3650 -subj "/CN=bbbbbbbb_bbbb_bbbb_bbbb_bbbbbbbbbbbb/O=KDE/OU=KDE Connect"
///     openssl x509 -in a.pem -pubkey -noout | openssl pkey -pubin -outform DER -out a.spki    # and b
///     (cat GREATER.spki LESSER.spki; printf 1766620800) | openssl dgst -sha256                # first 8 digits
enum Fixtures {
  static let timestamp: Int64 = 1_766_620_800
  static let code = "91DB 6241"
  static let ellipticCurveCertificate = decode("""
    MIICGDCCAZ2gAwIBAgIUNMog7sOmpEtqZJAyGeO7++4Dy9kwCgYIKoZIzj0EAwIwUzEtMCsGA1UEAwwkYWFhYWFhYWFfYWFhYV9h
    YWFhX2FhYWFfYWFhYWFhYWFhYWFhMQwwCgYDVQQKDANLREUxFDASBgNVBAsMC0tERSBDb25uZWN0MB4XDTI2MTIyNDIzNTkwM1oX
    DTM2MTIyMTIzNTkwM1owUzEtMCsGA1UEAwwkYWFhYWFhYWFfYWFhYV9hYWFhX2FhYWFfYWFhYWFhYWFhYWFhMQwwCgYDVQQKDANL
    REUxFDASBgNVBAsMC0tERSBDb25uZWN0MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAEisBAlKWbiN7/lLDPOTI9dVHnybb1RdBHiHT7
    bbrxYlJwxYWt7LZ1OEVA7FdNWCI6aqfAUQkYksoSD1p09z0HeabdJqqdZ5I1gQgswiuNQRISgKIVWd5sO8lZDRDJvZdIozIwMDAd
    BgNVHQ4EFgQUzCMPtMc1o7dj15yrou2F5VJHg2QwDwYDVR0TAQH/BAUwAwEB/zAKBggqhkjOPQQDAgNpADBmAjEA53G1WLQ0jSe0
    bF3WJgsAdO/4/5xREcaA3pN3JlKYh2pRGP2qLzgX2zI2FzJuOyQLAjEA82g3mTtgEs1HKmhHuTp73eGJdL4GzPAuzgixRd2+54tR
    4tYlB41G3j54WUIy7Z9X
    """)
  static let rsaCertificate = decode("""
    MIIDZjCCAk6gAwIBAgIUSaCs96KOV9Ixo+Cuz3JhSn6ltncwDQYJKoZIhvcNAQELBQAwUzEtMCsGA1UEAwwkYmJiYmJiYmJfYmJi
    Yl9iYmJiX2JiYmJfYmJiYmJiYmJiYmJiMQwwCgYDVQQKDANLREUxFDASBgNVBAsMC0tERSBDb25uZWN0MB4XDTI2MTIyNDIzNTkw
    M1oXDTM2MTIyMTIzNTkwM1owUzEtMCsGA1UEAwwkYmJiYmJiYmJfYmJiYl9iYmJiX2JiYmJfYmJiYmJiYmJiYmJiMQwwCgYDVQQK
    DANLREUxFDASBgNVBAsMC0tERSBDb25uZWN0MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAmoWoS7MJUuEfvBtte9Vk
    gE1WQTbSSzkoytjOKQmk6nW5pYpdaaAMFYAQmwGqBmLAh1OadZHyw8aTiiJetXxJGNNPn6HsDdccASTDPvnanP1EhWe67Rw8GOBA
    Zk/5kZqwwr9zD6QIKfK6EzWsZMO3KsqiwisudFWYo5wYCatKKwCc96uIGVDyquyTl+iEi85q3MjuEMnj8QHOwWpAwCguxtk7AXp/
    Lvwr5Crq8Xnwu/M/QLcR6cmBtJx9538s21mMxE0UgWYI98XaoMt8wR1seHQOCeokyfrtIm0pOzKzoedM1QFDdFS1Y2aS5M/Cy8Ym
    gaZs1jM8MpMdUcFyOCH+rQIDAQABozIwMDAdBgNVHQ4EFgQUK4Bi2nhlPHw5gFGysPdQbJVMNXMwDwYDVR0TAQH/BAUwAwEB/zAN
    BgkqhkiG9w0BAQsFAAOCAQEAPI7RoZS06MpM1Wa007P5qnIpyj7mzT690tPh5YBiKL0xVz7eMdmIU4VyzJT5RbEUB5Tt48jNI+O9
    lFPxGvzoKYmxosTeFy1jHAhsutw5H+6mXYF3qINILYYzLr+roSxPipt1b124d8yjWDtyWIR7MoBZXX6v/yX2iJ3VinaTe1X/vId6
    6sDgIy0rdUZikI0pNwu+UOpEiUkK8KBvAtWx2sXSv1VuGMTOQ/rCBWvUAmK8edn1jMpK4i85V9yVXDrWxLOxCMMnBppluKFCE0Is
    /ZzCWPsXwZdZ9IQjZ/A8uLptjzzhSNlMR5lDGz2klxzL5KKL7TxnHHTXl22qXUht0w==
    """)

  private static func decode(_ base64: String) -> [UInt8] {
    Array(Data(base64Encoded: base64, options: .ignoreUnknownCharacters)!)
  }
}
