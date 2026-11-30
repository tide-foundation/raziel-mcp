using Ork.Forseti.Sdk;
using Cryptide.Tools;
using Ork.Shared.Models.Contracts;
using System;
using System.Collections.Generic;
using System.Text;

// Pawssport per-pet access.
//
// Records for a pet are encrypted with the tag "pet:{petId}". This contract
// requires the executor to hold the realm role of the same name. Consent is
// therefore a role grant, and revoking it locks the vet out immediately —
// no re-keying, no re-encryption, because the ORK network refuses to
// participate in the decryption at all.
public class Contract : IAccessPolicy
{
    private bool isEncryptionRequest = false;
    private List<string> DataTags = new();

    public PolicyDecision ValidateData(DataContext ctx)
    {
        // Encrypt and decrypt lay their tags out at different offsets.
        if (ctx.RequestId == "PolicyEnabledEncryption:1") isEncryptionRequest = true;
        else if (ctx.RequestId == "PolicyEnabledDecryption:1") isEncryptionRequest = false;
        else return PolicyDecision.Deny("This contract handles only encryption/decryption requests");

        if (ctx.Policy.ExecutionType != ExecutionType.PRIVATE)
            return PolicyDecision.Deny("Policy against this contract must be PRIVATE");

        ReadOnlyMemory<byte> data = ctx.Data;
        if (isEncryptionRequest)
        {
            var first = data.GetValue(1);
            for (int i = 2; first.TryGetValue(i, out var tag); i++)
                DataTags.Add(Encoding.UTF8.GetString(tag.Span));
        }
        else
        {
            var first = data.GetValue(0);
            for (int i = 3; first.TryGetValue(i, out var tag); i++)
                DataTags.Add(Encoding.UTF8.GetString(tag.Span));
        }

        if (DataTags.Count == 0)
            return PolicyDecision.Deny("At least one data tag is required");

        // Only ever act on our own namespace.
        foreach (var tag in DataTags)
            if (!tag.StartsWith("pet:"))
                return PolicyDecision.Deny("Tag must be of the form pet:{petId}");

        return PolicyDecision.Allow();
    }

    public PolicyDecision ValidateExecutor(ExecutorContext ctx)
    {
        var executor = new DokenDto(ctx.Doken);
        var decision = Decision.RequireNotExpired(executor);

        // The caller must hold a role named exactly after every tag they touch.
        foreach (var tag in DataTags)
            decision = decision.RequireRole(executor, tag);

        return decision;
    }
}
