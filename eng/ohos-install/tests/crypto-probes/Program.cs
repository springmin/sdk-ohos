using System.Diagnostics;
using System.Net.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;

// Parallel OpenSSL probes for the OpenHarmony crypto shim.
//
// The 3.6.5 shim crashed with a jemalloc double free when RSA public keys were
// exported concurrently; 3.5.10 passes. These probes are deliberately stronger
// than a sequential hash/X509 check:
//   hashpar   parallel SHA-256/SHA-512/HMAC over 1 MiB buffers
//   keyonly   parallel RSA-2048 key generation
//   exportpar parallel RSA key generation + ExportSubjectPublicKeyInfo
//   keygenpar parallel key generation + CertificateRequest + SKI + PFX round-trip
//   x509par   parallel RSA/ECDSA + self-signed cert + custom-root chain build
//   tls       SslStream handshake against a public HTTPS endpoint (system CA)
static class Program
{
    static int Main(string[] args)
    {
        string mode = args.Length > 0 ? args[0] : "all";
        int workers = 8;
        int iterations = 8;
        if (mode is not "tls" and not "info")
        {
            if (args.Length > 1 && int.TryParse(args[1], out int w)) workers = w;
            if (args.Length > 2 && int.TryParse(args[2], out int n)) iterations = n;
        }
        int rc;
        try
        {
            rc = mode switch
            {
                "info" => Info(),
                "hashpar" => HashPar(workers),
                "keyonly" => KeyOnly(workers, iterations),
                "exportpar" => ExportPar(workers, iterations),
                "keygenpar" => KeyGenPar(workers, iterations),
                "x509par" => X509Par(workers),
                "tls" => Tls(args.Length > 1 ? args[1] : "https://api.github.com/"),
                "all" => Info() | HashPar(workers) | ExportPar(workers, iterations)
                          | KeyGenPar(workers, iterations) | X509Par(workers),
                _ => Unknown(mode),
            };
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"FAIL {ex.GetType().Name}: {ex.Message}");
            rc = 1;
        }

        Console.WriteLine(rc == 0 ? "PROBE OK" : "PROBE FAIL");
        return rc;
    }

    static int Unknown(string mode)
    {
        Console.Error.WriteLine($"unknown mode: {mode}");
        return 2;
    }

    static int Info()
    {
        Console.WriteLine($"RID={System.Runtime.InteropServices.RuntimeInformation.RuntimeIdentifier}");
        Console.WriteLine($"Framework={System.Runtime.InteropServices.RuntimeInformation.FrameworkDescription}");
        Console.WriteLine($"OS={System.Runtime.InteropServices.RuntimeInformation.OSDescription}");
        Console.WriteLine($"SHA256={Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes("ohos-r4-probe")))}");
        return 0;
    }

    static int RunParallel(string name, int workers, Action<int> body)
    {
        var sw = Stopwatch.StartNew();
        int failures = 0;
        Parallel.For(0, workers, new ParallelOptions { MaxDegreeOfParallelism = workers }, i =>
        {
            try
            {
                body(i);
            }
            catch (Exception ex)
            {
                Interlocked.Increment(ref failures);
                Console.Error.WriteLine($"{name} worker {i}: {ex.GetType().Name}: {ex.Message}");
            }
        });
        sw.Stop();
        Console.WriteLine($"{name} workers={workers} failures={failures} elapsed={sw.ElapsedMilliseconds}ms");
        return failures == 0 ? 0 : 1;
    }

    static int HashPar(int workers)
    {
        var payloads = new byte[workers][];
        for (int i = 0; i < workers; i++)
        {
            payloads[i] = RandomNumberGenerator.GetBytes(1024 * 1024);
        }

        return RunParallel("hashpar", workers, i =>
        {
            for (int n = 0; n < 32; n++)
            {
                byte[] h256 = SHA256.HashData(payloads[i]);
                byte[] h512 = SHA512.HashData(payloads[i]);
                byte[] hm = HMACSHA256.HashData(payloads[i], payloads[(i + 1) % workers]);
                if (h256.Length != 32 || h512.Length != 64 || hm.Length != 32)
                {
                    throw new CryptographicException("unexpected digest length");
                }
            }
        });
    }

    static int KeyOnly(int workers, int iterations)
    {
        return RunParallel("keyonly", workers, _ =>
        {
            for (int k = 0; k < iterations; k++)
            {
                using RSA rsa = RSA.Create(2048);
                if (rsa.KeySize != 2048)
                {
                    throw new CryptographicException("unexpected key size");
                }
            }
        });
    }

    static int ExportPar(int workers, int iterations)
    {
        return RunParallel("exportpar", workers, _ =>
        {
            for (int k = 0; k < iterations; k++)
            {
                using RSA rsa = RSA.Create(2048);
                byte[] spki = rsa.ExportSubjectPublicKeyInfo();
                if (spki.Length == 0)
                {
                    throw new CryptographicException("empty SubjectPublicKeyInfo");
                }
            }
        });
    }

    static int KeyGenPar(int workers, int iterations)
    {
        return RunParallel("keygenpar", workers, i =>
        {
            for (int k = 0; k < iterations; k++)
            {
                using RSA rsa = RSA.Create(2048);
                var req = new CertificateRequest(
                    $"CN=kg-{i}-{k}", rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
                req.CertificateExtensions.Add(new X509BasicConstraintsExtension(true, false, 0, true));
                req.CertificateExtensions.Add(new X509SubjectKeyIdentifierExtension(req.PublicKey, false));
                using X509Certificate2 cert = req.CreateSelfSigned(
                    DateTimeOffset.UtcNow.AddMinutes(-5), DateTimeOffset.UtcNow.AddDays(1));
                byte[] pfx = cert.Export(X509ContentType.Pfx, "probe");
                using X509Certificate2 round = X509CertificateLoader.LoadPkcs12(pfx, "probe");
                if (round.Subject.Length == 0)
                {
                    throw new CryptographicException("PKCS#12 round-trip lost the subject");
                }
            }
        });
    }

    static int X509Par(int workers)
    {
        return RunParallel("x509par", workers, i =>
        {
            using RSA rsa = RSA.Create(2048);
            var req = new CertificateRequest(
                $"CN=ohos-r4-{i}", rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
            req.CertificateExtensions.Add(new X509BasicConstraintsExtension(true, false, 0, true));
            req.CertificateExtensions.Add(new X509SubjectKeyIdentifierExtension(req.PublicKey, false));

            using X509Certificate2 cert = req.CreateSelfSigned(
                DateTimeOffset.UtcNow.AddMinutes(-5),
                DateTimeOffset.UtcNow.AddDays(1));

            byte[] pfx = cert.Export(X509ContentType.Pfx, "probe");
            using X509Certificate2 round = X509CertificateLoader.LoadPkcs12(pfx, "probe");
            using RSA pub = round.GetRSAPublicKey()!;
            byte[] data = RandomNumberGenerator.GetBytes(4096);
            byte[] sig = rsa.SignData(data, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
            if (!pub.VerifyData(data, sig, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1))
            {
                throw new CryptographicException("RSA signature verification failed");
            }

            using var chain = new X509Chain();
            chain.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
            chain.ChainPolicy.CustomTrustStore.Add(round);
            chain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
            if (!chain.Build(round))
            {
                throw new CryptographicException(
                    $"chain build failed: {chain.ChainStatus.FirstOrDefault().StatusInformation}");
            }

            using ECDsa ecdsa = ECDsa.Create(ECCurve.NamedCurves.nistP256);
            byte[] esig = ecdsa.SignData(data, HashAlgorithmName.SHA256);
            if (!ecdsa.VerifyData(data, esig, HashAlgorithmName.SHA256))
            {
                throw new CryptographicException("ECDSA signature verification failed");
            }
        });
    }

    static int Tls(string url)
    {
        var uri = new Uri(url);
        using var tcp = new System.Net.Sockets.TcpClient();
        tcp.Connect(uri.Host, uri.Port == -1 ? 443 : uri.Port);
        using var ssl = new SslStream(tcp.GetStream(), false, (_, cert, chain, errors) =>
        {
            Console.WriteLine($"remote={cert?.Subject}");
            Console.WriteLine($"policyErrors={errors}");
            if (chain != null)
            {
                Console.WriteLine($"chainStatus={string.Join(";", chain.ChainStatus.Select(c => c.Status))}");
            }
            return errors == SslPolicyErrors.None;
        });
        ssl.AuthenticateAsClient(new SslClientAuthenticationOptions
        {
            TargetHost = uri.Host,
            EnabledSslProtocols = System.Security.Authentication.SslProtocols.Tls12
                | System.Security.Authentication.SslProtocols.Tls13,
        });
        Console.WriteLine($"tls={ssl.SslProtocol} cipher={ssl.NegotiatedCipherSuite}");
        return ssl.IsEncrypted && ssl.IsAuthenticated ? 0 : 1;
    }
}
