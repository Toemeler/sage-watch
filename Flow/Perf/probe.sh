#!/bin/bash
# What the watchOS SDK allows (GPU, drawing) and which counters this machine has.
S=$(xcrun --sdk watchos --show-sdk-path)
F="$S/System/Library/Frameworks"
echo "SDK $S"
echo "== machine"; sysctl -n machdep.cpu.brand_string hw.ncpu hw.nperflevels hw.perflevel0.name kern.hv_vmm_present 2>/dev/null
echo "== frameworks"; for n in Metal MetalKit MetalPerformanceShaders QuartzCore CoreImage IOSurface CoreVideo SceneKit SpriteKit RealityKit MetricKit Accelerate AVFoundation VideoToolbox; do [ -d "$F/$n.framework" ] && echo "yes $n" || echo "no  $n"; done
echo "== SwiftUI"
for U in "$F/SwiftUI.framework" "$F/SwiftUICore.framework"; do
  I=$(ls "$U"/Modules/*.swiftmodule/arm64*-watchos.swiftinterface 2>/dev/null | head -1)
  [ -z "$I" ] && continue
  echo "-- $I"
  for n in "struct Shader " "struct ShaderLibrary" "func colorEffect" "func layerEffect" "func distortionEffect" "struct MeshGradient" "func drawingGroup" "struct Canvas" "struct SceneView" "struct SpriteView" "func contentTransition"; do
    echo "## $n"; grep -n -B4 "$n" "$I" | grep -E "available|$n" | cut -c1-200 | head -8
  done
done
echo "== SpriteKit"; grep -n -E "WATCH|watchos" "$F/SpriteKit.framework/Headers/SKShader.h" "$F/SpriteKit.framework/Headers/SKEffectNode.h" "$F/SpriteKit.framework/Headers/SKMutableTexture.h" "$F/SpriteKit.framework/Headers/SKTexture.h" "$F/SpriteKit.framework/Headers/SKView.h" 2>&1 | cut -c1-260 | head -30
grep -n -E "@interface|shader" "$F/SpriteKit.framework/Headers/SKShader.h" "$F/SpriteKit.framework/Headers/SKSpriteNode.h" | cut -c1-220 | head
echo "== SceneKit"; grep -n -E "shaderModifiers|minimumLanguageVersion|watch" "$F/SceneKit.framework/Headers/SCNShadable.h" | cut -c1-220 | head -20
grep -n -E "@interface SCNProgram|watch" "$F/SceneKit.framework/Headers/SCNProgram.h" "$F/SceneKit.framework/Headers/SCNRenderer.h" "$F/SceneKit.framework/Headers/SCNTechnique.h" 2>&1 | cut -c1-220 | head
ls "$F/SpriteKit.framework/Modules" "$F/SceneKit.framework/Modules" "$F/_SpriteKit_SwiftUI.framework" "$F/_SceneKit_SwiftUI.framework" 2>/dev/null
echo "== counters"; grep -n -E "task_energy|gpu_energy|TASK_POWER_INFO_V2 " "$S/usr/include/mach/task_info.h"; ls "$S/usr/include/libproc.h" "$S/usr/include/sys/resource.h" 2>&1; grep -n -E "ri_energy_nj|ri_instructions|ri_billed_energy" "$S/usr/include/sys/resource.h" | head
grep -rn "batteryLevel" "$F/WatchKit.framework/Headers/WKInterfaceDevice.h" | cut -c1-200
echo "== instruments"; xcrun xctrace list templates 2>&1 | head -40
echo "== watch simulators"; xcrun simctl list runtimes | grep -i watch; xcrun simctl list devicetypes | grep -i "SE"
cat > /tmp/c.c <<'EOC'
#include <stdio.h>
#include <mach/mach.h>
#include <libproc.h>
#include <sys/resource.h>
#include <unistd.h>
#include <time.h>
int main(void) {
  volatile double x = 1; for (long i = 0; i < 400000000; i++) x = x * 1.0000001 + 1e-9;
  struct task_power_info_v2 p; mach_msg_type_number_t n = TASK_POWER_INFO_V2_COUNT;
  kern_return_t r = task_info(mach_task_self(), TASK_POWER_INFO_V2, (task_info_t)&p, &n);
  printf("task_info %d user %llu energy %llu wakeups %llu gpu %llu\n", r, p.cpu_energy.total_user, p.task_energy, p.cpu_energy.task_interrupt_wakeups, p.gpu_energy.task_gpu_utilisation);
  struct rusage_info_v6 v; int q = proc_pid_rusage(getpid(), RUSAGE_INFO_V6, (rusage_info_t *)&v);
  printf("rusage %d instructions %llu cycles %llu energy_nj %llu billed %llu footprint %llu cpu %llu\n", q, v.ri_instructions, v.ri_cycles, v.ri_energy_nj, v.ri_billed_energy, v.ri_phys_footprint, v.ri_user_time);
  return 0;
}
EOC
xcrun clang -O1 /tmp/c.c -o /tmp/c && /tmp/c
exit 0
