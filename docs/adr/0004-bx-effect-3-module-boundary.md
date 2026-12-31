# Keep BX Effect 3.0 in one BoxLang module

BX Effect 3.0 will ship as a single BoxLang module with no additional production dependencies so that an application can adopt it for one workflow without assembling a stack of packages.
We will use native BoxLang facilities and JVM interoperability, and consider custom Java code only if profiling identifies a substantial bottleneck that practical BoxLang changes cannot resolve.
The redesign preserves the safety guarantees of 2.x while allowing public APIs to change without compatibility aliases when a simpler BoxLang workflow justifies the break.
