import com.android.apksig.ApkVerifier;
import java.io.File;
import java.security.MessageDigest;
import java.util.HexFormat;

// Read the verified certificate directly. apksigner's text labels vary by SDK.
class VerifyApk {
    public static void main(String[] args) throws Exception {
        var result = new ApkVerifier.Builder(new File(args[0])).build().verify();
        if (!result.isVerified() || result.getSignerCertificates().size() != 1) {
            throw new SecurityException("Expected a verified APK with exactly one signer");
        }
        var certificate = result.getSignerCertificates().get(0);
        var digest = MessageDigest.getInstance("SHA-256").digest(certificate.getEncoded());
        var fingerprint = HexFormat.of().formatHex(digest);
        if (!fingerprint.equals(args[1])) {
            throw new SecurityException("Unexpected APK signing certificate SHA-256 " + fingerprint);
        }
        System.out.println("Verified APK signing certificate SHA-256 " + fingerprint);
    }
}
