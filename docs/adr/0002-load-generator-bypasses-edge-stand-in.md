# Performance is measured from the origin gateway inwards

The load generator plays the edge and calls each origin gateway directly with the client certificate, instead of going through the edge stand-in. The stand-in is a single small App Service instance that would saturate first and make the ingress patterns look alike. As a consequence every origin gateway must also admit the load generator's address, and the figures include no edge or internet latency.
