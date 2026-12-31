using System.Net.Http;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;

namespace RestApiTool
{
    public sealed class TlsPolicy
    {
        private readonly bool bestEffort;
        public TlsValidation Result { get; private set; }

        public TlsPolicy(HttpClientHandler handler, bool bestEffort)
        {
            this.bestEffort = bestEffort;
            handler.ServerCertificateCustomValidationCallback = (request, certificate, chain, errors) =>
            {
                if (certificate == null)
                    errors |= SslPolicyErrors.RemoteCertificateNotAvailable;
                else if (chain == null || chain.ChainElements.Count == 0)
                    errors |= SslPolicyErrors.RemoteCertificateChainErrors;

                return Validate(errors, chain == null ? null : chain.ChainStatus);
            };
        }

        public bool Validate(SslPolicyErrors errors, X509ChainStatus[] statuses)
        {
            var validation = new TlsValidation(errors, statuses, bestEffort);
            // A GET or HEAD retry must not erase a prior revocation warning.
            if (Result == null || !validation.Accepted || validation.RevocationUnknownOnly)
                Result = validation;
            return validation.Accepted;
        }
    }

    public sealed class TlsValidation
    {
        private const X509ChainStatusFlags Unknown =
            X509ChainStatusFlags.OfflineRevocation | X509ChainStatusFlags.RevocationStatusUnknown;

        public SslPolicyErrors Errors { get; private set; }
        public X509ChainStatusFlags ChainStatus { get; private set; }
        public bool RevocationUnknownOnly { get; private set; }
        public bool Accepted { get; private set; }

        internal TlsValidation(SslPolicyErrors errors, X509ChainStatus[] statuses, bool bestEffort)
        {
            Errors = errors;
            if (statuses != null)
            {
                foreach (var status in statuses)
                    ChainStatus |= status.Status;
            }

            RevocationUnknownOnly = errors == SslPolicyErrors.RemoteCertificateChainErrors &&
                ChainStatus != X509ChainStatusFlags.NoError && (ChainStatus & ~Unknown) == 0;
            Accepted = (errors == SslPolicyErrors.None && ChainStatus == X509ChainStatusFlags.NoError) ||
                (bestEffort && RevocationUnknownOnly);
        }
    }
}
