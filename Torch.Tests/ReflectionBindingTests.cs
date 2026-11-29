using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using Torch.Utils;
using Xunit;

namespace Torch.Tests
{
    public class ReflectionBindingTests
    {
        public static IEnumerable<object[]> Bindings() => TestGame.Fields()
            .Where(f => f.IsDefined(typeof(ReflectedMemberAttribute), false) || f.IsDefined(typeof(ReflectedEventReplaceAttribute), false))
            .Select(f => new object[] { TestGame.Key(f) });

        [Theory]
        [MemberData(nameof(Bindings))]
        public void Resolves(string binding)
        {
            FieldInfo field = TestGame.ResolveField(binding);
            try
            {
                Assert.True(ReflectedManager.Process(field));
                object value = field.GetValue(null);
                Assert.NotNull(value);
                if (value is Func<ReflectedEventReplacer> replacer)
                    Assert.NotNull(replacer());
            }
            catch (Exception e) when (!(e is Xunit.Sdk.XunitException))
            {
                Exception inner = TestGame.Unwrap(e);
                throw new Exception($"{binding}: {inner.GetType().Name}: {inner.Message}", inner);
            }
        }
    }
}
