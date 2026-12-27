# Extend a PR-delivery graph using only the verified post-delivery revision.
def field($type): {type:$type,required:true};
def str: {kind:"string"};
def rec($f): {kind:"record",fields:$f};
def optional($fields): $fields | map_values(.required=false);
def binding($name): {target:[$name],value:{source:"state",path:[$name]}};
def result($node;$channel;$path;$dest):
  {target:[$dest],value:{node:$node,channel:$channel,path:[$path]}};
def context: {stage:field(str),pinsJson:field(str)};
def briefs: {contractBrief:field(str),failureBrief:field(str)};
def inputs: (context + {headRevision:field(str),task:field(str)});
def testResult: rec({name:field(str),verdict:field(str),report:field(str)});
def outputs: {
  tests: field({kind:"array",items:testResult}),
  contractDecision:field({kind:"enum",values:["pass","reject"]}), contractReport:field(str),
  failureDecision:field({kind:"enum",values:["pass","reject"]}), failureReport:field(str)
};
def requiredTests: {
  kind:"step",name:"required_tests",worker:"responses.tests@1",attempts:1,
  input:rec(inputs),inputBindings:(inputs|keys|map(binding(.))),
  output:rec({tests:outputs.tests}),
  writeBindings:[result("required_tests";"out";"tests";"tests")]
};
def reviewer($role;$focus): {
  kind:"verifier",name:$role,worker:("responses."+$role+"@1"),attempts:1,
  input:rec(inputs + {($role+"Brief"):field(str)}),
  inputBindings:((inputs|keys|map(binding(.)))+[binding($role+"Brief")]),
  instructions:("You are the "+$role+" reviewer. Your assigned review scope is the "+$role+"Brief field. Explicitly exercise that scope and identify it in your report. Do not review on behalf of the other verifier. Independently inspect the immutable candidate specified by headRevision using git show or git archive. Judge that exact revision and pinsJson against the task for stage. Never edit the repository or publish anything. " + $focus +
    " Return signal verdict=pass only when all requirements assigned to you are supported by evidence. Otherwise reject. Output report must identify your observations and supporting paths or commands. Never infer test success from worker prose."),
  signals:{verdict:["pass","reject"]}, diagnostic:rec({}),
  output:rec({report:field(str)}),
  writeBindings:[result($role;"signal";"verdict";($role+"Decision")),
                 result($role;"out";"report";($role+"Report"))]
};
def tail($state;$done):
  ($state.fields + optional(outputs)) as $fields |
  {kind:"seq",name:"certify_candidate",state:rec($fields),promotedStatePaths:[],
   children:[requiredTests,
    {kind:"par",name:"receipt_reviews",join:{kind:"all"},state:rec($fields),
     promotedStatePaths:(outputs|keys|map(select(.!="tests")|[.])),
     branches:[
       reviewer("contract";"Check the documented wire contracts, public API and compatibility."),
       reviewer("failure";"Check failure paths, invalid input, interrupted operations and regression coverage.")]},
     {kind:"choice",name:"complete_evidence",state:rec($fields),promotedStatePaths:[],
      branches:[{when:{kind:"any",guards:(["required_tests","contract","failure"]|map(
          {kind:"in",value:{source:"error",name:.,field:null},labels:["crash","malformed","refusal","timeout"]}))},
        node:{kind:"fail",name:"missing_evidence",reason:"missing_evidence"}}],
      otherwise:($done | .output.fields += (context + outputs) |
       .bindings += ((context + outputs)|keys|map(binding(.))))}]};
if ([..|objects|select(.kind=="succeed" and .name=="done")]|length)!=1
then error("Expected one PR success path") else . end |
.initialInput.fields += (context + briefs) |
walk(if type=="object" and has("state") and .state.kind=="record"
     then .state.fields += (context + briefs) else . end) |
walk(if type=="object" and .kind=="choice" and .otherwise.name=="done"
     then .otherwise=tail(.state;.otherwise) else . end)
